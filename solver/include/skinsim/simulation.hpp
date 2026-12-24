// Quasi-static simulation of the skin sheet.
//
// "Quasi-static" means there is no inertia: at every moment the sheet sits in
// (or is moving towards) mechanical equilibrium. That is the right model for
// skin being slowly pulled with forceps, and it is far more stable than
// simulating velocities and accelerations.
//
// The state is the vector x of all node positions, laid out x0, y0, x1, y1, ...
// (2N numbers, "degrees of freedom" or dofs). The total potential energy is
//
//   E(x) = sum over triangles   thickness * area * W(F)          (skin; with wrinkling,
//                                W blends in the relaxed energy of wrinkling.hpp)
//        + sum over nodes       1/2 k A_i |x_i - X_i|^2          (tethers)
//        + sum over grabs       psi(|p(x) - target|)             (fingers)
//        + sum over sutures     1/2 k_s max(0, |a(x) - b(x)| - L)^2   (stitches tied to length L;
//                                a, b = centres of the two bite strips; while the
//                                hand pulls the thread with tension P, the term
//                                becomes 2P s + 1/2 k_s max(0, s - L - 2P/k_s)^2,
//                                see "pulling a stitch tight" in simulation.cpp)
//        + sum over lip contacts 1/2 k_c h l/2 max(0, -g(x))^2  (lips pressed together;
//                                g = signed gap, < 0 where they overlap)
//
// where p(x) is the weighted centre of the grabbed patch of skin and psi is a
// spring that saturates at the maximum pull force (see simulation.cpp).
// Equilibrium = minimum of E. step() moves towards it with Newton's method.
#pragma once

#include <cstdint>
#include <limits>
#include <map>
#include <memory>
#include <vector>

#include <Eigen/Core>
#include <Eigen/SparseCore>

#include "skinsim/contact.hpp"
#include "skinsim/material.hpp"
#include "skinsim/mesh.hpp"
#include "skinsim/params.hpp"
#include "skinsim/wrinkling.hpp"

namespace skinsim {

// Diagnostics from one call to step(). Worth showing in a HUD: they tell you
// whether the solver is keeping up.
struct StepInfo {
    int iterations = 0;        // Newton iterations performed this call
    int line_search_cuts = 0;  // total step halvings (many = solver struggling)
    bool projected = false;    // exact Hessian was indefinite; used PSD-projected fallback
    bool regularized = false;  // the stiffness matrix needed a diagonal shift to factorize
    bool converged = false;    // residual below tolerance (sheet at rest)
    bool stalled = false;      // line search could not reduce energy further
    double energy = 0.0;       // total energy after the step, N*mm
    double residual = 0.0;     // largest net force on any free node, N
};

// A point of the skin (a "material point"): a triangle of the mesh and
// barycentric weights inside it. It moves with the skin as it deforms.
struct MaterialPoint {
    int triangle = -1;                                     // index into mesh().triangles
    Eigen::Vector3d weights = Eigen::Vector3d::Constant(1.0 / 3.0);  // sum to 1
};

// A suture, as reported for drawing and tension readout.
struct SutureInfo {
    int id = 0;
    Eigen::Vector2d a, b;  // current positions of its two ends, mm
    double force = 0.0;    // tension, N (0 when slack)
    double tightness = 0.0;    // as tied (see add_suture)
    double rest_length = 0.0;  // tied length between the two bite strips' centres, mm
    double bites = 0.0;        // bite(a) + bite(b), mm
    // Loop stress: average normal stress along the thread's direction in the
    // tissue the loop holds (both bite strips), MPa. Negative = the knot
    // squeezes that tissue; strongly negative suggests strangulation or the
    // suture cutting through.
    double loop_stress = 0.0;
    int thread = 0;            // USP size (5 = 5-0); 0 = ideal thread that never breaks
    double tension = 0.0;      // in the thread itself: force / 2 (the loop crosses the wound twice), N
    double strength = 0.0;     // the thread's knot-pull breaking strength, N (0 = unbreakable)
    double load = 0.0;         // tension / strength: 1 = at breaking point (0 if unbreakable)
    // The knot (see add_loose_suture): false while only the surgeon's first
    // (double) throw is laid, loose; true once tied off with the two locking
    // throws (a square knot).
    bool locked = true;
    double pull = 0.0;      // the hand's tension in the thread right now, N (0 = not pulled)
    double lip_gap = -1.0;  // distance between the wound edges the two bites reach, mm (-1 = unknown)
    double slack = 0.0;     // loop longer than the distance it spans, mm (0 = taut)
    double slid = 0.0;      // thread drawn through the knot since the stitch was placed, mm
};

// A suture that snapped (SutureParams::can_break): reported once.
struct SutureBreak {
    int id = 0;
    Eigen::Vector2d a, b;   // where its two ends were, mm
    double tension = 0.0;   // thread tension when it snapped, N
    int thread = 0;         // USP size
};

// Everything needed to tie a suture again exactly where it was, even on a
// different mesh of the same skin (undo of "cut suture", re-meshing).
// Ends are stored as rest (tissue) positions plus a point nudged a hair into
// the end's own triangle: both lips of an incision share rest positions, and
// the nudged point tells which lip the needle was in.
struct SutureRecord {
    int id = 0;
    Eigen::Vector2d rest_a, inside_a, rest_b, inside_b;
    double tightness = 0.0;
    int thread = 0;
    bool locked = true;
    double slid = 0.0;
};

// Contact between incision lips, as reported for drawing and readouts.
struct ContactInfo {
    int pairs = 0;              // lip nodes currently pressing on another lip
    double max_pressure = 0.0;  // MPa
    double total_force = 0.0;   // N, summed over the whole contact interface
    double max_overlap = 0.0;   // mm (the penalty's small, unavoidable overlap)
    Eigen::VectorXd node_pressure;  // per vertex, MPa (0 where not in contact)
};

// Per-point output fields for the heatmap.
enum class Field {
    MaxPrincipalStress,  // largest principal Cauchy stress, MPa (< 0 = compression)
    MinPrincipalStress,  // smallest principal Cauchy stress, MPa: < 0 where the skin
                         // is squeezed in some direction (where real skin puckers)
    VonMisesStress,      // von Mises equivalent stress, MPa (always >= 0)
    AreaChange,          // current / rest area, J (1 = unchanged)
    ExcessSkin,          // skin bunched into wrinkles: extra material length over the
                         // distance it spans, as a fraction (0.1 = 10%); 0 where taut.
                         // Where real skin puckers (dog-ears), see wrinkling.hpp.
};

// Principal stresses of one triangle (for drawing tension directions).
struct PrincipalStress {
    double s1 = 0.0, s2 = 0.0;  // largest and smallest principal Cauchy stress, MPa
    Eigen::Vector2d dir1 = Eigen::Vector2d::UnitX();  // unit direction of s1 (current shape)
};

// What a grab is doing right now (for drawing and for reporting forces).
struct GrabInfo {
    int id = 0;
    Eigen::Vector2d point;      // current centre of the grabbed patch, mm
    Eigen::Vector2d target;     // where the finger wants it, mm
    double force = 0.0;         // pulling force magnitude, N
    bool force_limited = false; // at max_force: the skin is lagging the finger
    double radius = 0.0;        // patch radius actually used, mm (0 = single triangle)
};

using SparseMatrix = Eigen::SparseMatrix<double>;

class Simulation {
public:
    // `explicit` stops C++ from silently converting a TriMesh into a
    // Simulation where you didn't ask for one.
    explicit Simulation(TriMesh mesh);

    // --- parameters (may change between any two steps) ---
    void set_params(const TissueParams& params);
    const TissueParams& params() const { return params_; }
    void set_grab_params(const GrabParams& params);
    const GrabParams& grab_params() const { return grab_params_; }
    void set_suture_params(const SutureParams& params);
    const SutureParams& suture_params() const { return suture_params_; }

    // --- state ---
    const TriMesh& mesh() const { return mesh_; }
    // Current positions as a 2 x N matrix, viewing the same memory as the dof
    // vector (no copy). The Map type is Eigen's "view" of existing memory.
    Eigen::Map<const Eigen::Matrix2Xd> positions() const {
        return Eigen::Map<const Eigen::Matrix2Xd>(x_.data(), 2, mesh_.vertex_count());
    }
    // The solver's own state. The same as positions(), except while a shape is
    // being shown in its place (see show()).
    const Eigen::VectorXd& dofs() const { return solved_.size() > 0 ? solved_ : x_; }
    // Set all positions (e.g. carried over from a previous mesh). Pinned nodes
    // are put back at rest: by definition they cannot be anywhere else.
    void set_dofs(const Eigen::VectorXd& x);
    // Show another shape than the solver's (Sheet::present() uses this to hide
    // the solver's trial shapes). positions() and everything found by looking
    // at or touching the skin (picking, cutting, markings, stress maps) then
    // refer to the shape shown; forces and the solve itself keep to dofs().
    // An empty vector ends it.
    void show(const Eigen::VectorXd& shape);
    // The lips are lifted, being laid down or being pushed apart: until the
    // skin is at rest, dofs() are the solver's trials, not a movement of skin.
    bool sorting_lips() const { return sorting_lips_; }
    bool lifted() const { return lips_ == Lips::Lifted; }
    void reset();  // back to rest, grabs released (sutures stay: they are surgery, not handling)

    // --- interaction ---
    // Grab the skin under `point` (current configuration, mm). The pull is
    // spread over the skin within grab_params().radius, but only over skin
    // connected to the grabbed spot: forceps on one lip of an incision don't
    // pick up the other lip, even if it lies within the radius. `id` is chosen by the
    // caller, e.g. the touch index, so several fingers can grab at once.
    // Returns false if the point is not on the sheet.
    bool grab(int id, const Eigen::Vector2d& point);
    // Move the finger. The grabbed patch keeps its offset from the finger.
    void move_grab(int id, const Eigen::Vector2d& finger);
    void release_grab(int id);
    void release_all_grabs();
    int grab_count() const { return static_cast<int>(grabs_.size()); }
    std::vector<GrabInfo> grab_info() const;
    // Re-create the grabs of `other` (a simulation of the same skin on a
    // different mesh, e.g. before a cut) on this one: same patch centre, same
    // radius, same pull and same finger offset, so a held grab continues
    // seamlessly across re-meshing. Call after set_dofs().
    void adopt_grabs(const Simulation& other);

    // --- sutures ---
    // Tie a suture from needle entry a to exit b. Each side pulls on its
    // "bite": a strip of tissue (SutureParams::strip_width wide) from the
    // needle hole to the nearest wound edge. The thread is tied so that at
    // tightness 0 the wound edges just meet; tightness t shortens the loop by
    // t x (bite a + bite b) (squeezing the tissue in it), t < 0 leaves it loose.
    // Returns the suture id, or -1 if a point is invalid.
    // `thread` is the USP size (see thread_strength); 0 = an ideal thread that
    // never breaks.
    int add_suture(const MaterialPoint& a, const MaterialPoint& b, double tightness = 0.0, int thread = 0);
    // Re-tie an existing suture with a new tightness.
    bool set_suture_tightness(int id, double tightness);

    // --- stitching by hand ---
    // A stitch placed with the first throw of a surgeon's knot laid loosely:
    // the loop is SutureParams::loose_slack x (bite a + bite b) longer than
    // the distance it spans, so it carries no tension until pulled.
    // add_suture() instead makes a finished (locked) knot at once.
    int add_loose_suture(const MaterialPoint& a, const MaterialPoint& b, int thread = 0);
    // Undo a suture's knot back to that loose first throw (same needle holes).
    bool make_suture_loose(int id);
    // The hand holds the thread and pulls with this tension (N). The thread
    // slides through the knot, so the loop closes with twice that force (it
    // crosses the wound twice) until the skin resists as hard. While held,
    // the tension follows the hand both ways, down to what the knot held
    // when the grab began. A pull beyond the thread's strength snaps it at
    // once (if snapping is on).
    bool set_suture_pull(int id, double tension);
    // The hand lets go: the knot holds the loop as short as the pull drew
    // it (a ratchet: it never slips back), so the tension stays.
    bool release_suture_pull(int id);
    // The hand holds the thread and has drawn `mm` of it through the knot
    // since it took hold (the app's gesture: the finger's travel, in mm on
    // the skin). The loop shortens by as much (1:1): the slack goes first,
    // then the gap closes at about the hand's speed, and the tension is
    // whatever the skin resists with. Giving thread back (less mm) lengthens the loop again, but never
    // past what it was when the hand took hold. Let go: release_suture_pull.
    bool set_suture_drawn(int id, double mm);
    // Let go and tie the knot off with the two locking throws (square).
    // A locked knot can still be pulled tighter (and let go again).
    bool lock_suture(int id);
    // Take the locking throws back off (undo of lock_suture): the knot holds
    // the same loop length, but counts as loose again.
    bool unlock_suture(int id);
    // Swap a suture's thread for another size (same tightness, same bites).
    bool set_suture_thread(int id, int thread);
    // Snapshot of a suture, and tying it again from one (with its old id if
    // that is free). restore_suture returns the id, or -1 if an end is no
    // longer on skin (e.g. excised).
    bool suture_record(int id, SutureRecord& out) const;
    int restore_suture(const SutureRecord& record);
    // Sutures that snapped since the last call (oldest first), then forgets them.
    std::vector<SutureBreak> take_suture_breaks();
    // The nodes and weights (summing to 1) of one side's bite strip
    // (side 0 = entry, 1 = exit). For tests and drawing.
    bool suture_strip(int id, int side, std::vector<int>& nodes, std::vector<double>& weights) const;
    bool remove_suture(int id);
    void clear_sutures();
    int suture_count() const { return static_cast<int>(sutures_.size()); }
    std::vector<SutureInfo> suture_info() const;
    // Re-create the sutures of `other` (same skin, different mesh) at the
    // same material points, keeping their ids. Like adopt_grabs.
    void adopt_sutures(const Simulation& other);

    // Where a suture can go: the point on an incision lip nearest to `point`
    // (current shape), if within max_distance (mm).
    bool nearest_lip_point(const Eigen::Vector2d& point, double max_distance, MaterialPoint& out) const;
    // The matching point on the opposite lip: the point that was joined to
    // `p` before the cut (same rest position). False at a cut's tip, where
    // there is no opposite lip.
    bool opposite_lip_point(const MaterialPoint& p, MaterialPoint& out) const;
    // Current position of a material point.
    Eigen::Vector2d position_of(const MaterialPoint& p) const;
    // The material point under `point` (current shape). False if not on skin.
    bool material_point_at(const Eigen::Vector2d& point, MaterialPoint& out) const;
    // Distance at rest from a material point to the nearest incision: the
    // "bite" of a suture entering the skin there. 0 if there are no incisions.
    double bite(const MaterialPoint& p) const;

    // --- contact between incision lips ---
    void set_contact_params(const ContactParams& params);
    const ContactParams& contact_params() const { return contact_params_; }
    ContactInfo contact_info() const;

    // Does skin lie on top of other skin, beyond the hair's breadth of overlap
    // that pressed lips have? step() frees such tangles by itself (see "Freeing
    // tangled lips" in simulation.cpp).
    bool tangled() const;

    // --- undermining ---
    // Per vertex, 0 = attached as normal, 1 = fully undermined (tether reduced
    // to TissueParams::undermined_tether of its value). Sheet computes it
    // from the painted brush strokes.
    void set_undermining(const Eigen::VectorXd& u);
    const Eigen::VectorXd& undermining() const { return undermining_; }
    // Rest position of a material point.
    Eigen::Vector2d rest_position_of(const MaterialPoint& p) const;
    // Where the tissue at rest point X is now. False if X is not on the skin
    // (e.g. inside an excised defect).
    bool current_position_at_rest(const Eigen::Vector2d& X, Eigen::Vector2d& out) const;

    // --- markings (see marks.cpp) ---
    // A line drawn on the skin at rest (a pen marking, a lesion outline) as
    // the tissue under it is now. Sampled every max_step mm, so it bends with
    // the skin instead of cutting corners, and broken where it crosses an
    // incision (each piece ends on its own lip, nothing is drawn across an
    // open wound) or leaves the skin (an excised hole, past the border).
    // Pieces with fewer than 2 points are left out. For a closed shape, repeat
    // the first point at the end.
    std::vector<std::vector<Eigen::Vector2d>> map_rest_polyline(const std::vector<Eigen::Vector2d>& rest,
                                                                 double max_step = 0.5) const;
    // The same, as material points: they only depend on the mesh, so they are
    // computed once per polyline and mesh (cached here) and stay valid while
    // the skin moves.
    const std::vector<std::vector<MaterialPoint>>& rest_polyline_points(const std::vector<Eigen::Vector2d>& rest,
                                                                         double max_step) const;

    // --- output ---
    // One value per mesh triangle (0 for degenerate triangles, which the
    // solver skips). Stress is the Cauchy ("true") stress in the deformed skin.
    //
    // relative = true: stress minus the stress of resting, intact skin (the
    // in-vivo prestress, the same everywhere at rest). That is the stress the
    // surgery added: untouched skin reads 0 however tight the skin is.
    // Ignored for AreaChange and ExcessSkin.
    Eigen::VectorXd triangle_field(Field field, bool relative = false) const;
    // One value per vertex: the area-weighted average of the surrounding
    // triangles, the usual way to draw smooth FEM results.
    Eigen::VectorXd vertex_field(Field field, bool relative = false) const;
    // Principal stresses and direction per triangle (relative as above).
    std::vector<PrincipalStress> triangle_principal(bool relative = false) const;
    // Cauchy stress of resting, intact skin (from the prestretch alone), MPa.
    Eigen::Matrix2d resting_stress() const;

    // --- solving ---
    // Run up to max_iterations Newton iterations. Returns immediately (and
    // cheaply) if the sheet is already in equilibrium and nothing changed.
    StepInfo step(int max_iterations);
    double residual_tolerance() const;
    // The skin counts as at rest when no node feels a net force above this
    // fraction of the problem's typical force. The default is near rounding
    // error, for comparisons; 1e-5 is already far below what can be seen.
    void set_rest_tolerance(double fraction) { rest_tolerance_ = std::max(fraction, 1e-10); }
    double rest_tolerance() const { return rest_tolerance_; }

    // --- the underlying maths, public so tests (and later Python) can check them ---
    double energy(const Eigen::VectorXd& x) const;
    Eigen::VectorXd gradient(const Eigen::VectorXd& x) const;
    // project_psd=false gives the exact Hessian (for finite-difference checks);
    // true clips each element to positive semi-definite (Newton's fallback).
    // include_springs=false leaves out the grabs and sutures, whose dense patch blocks
    // step() handles separately (see with_ties() in simulation.cpp).
    SparseMatrix hessian(const Eigen::VectorXd& x, bool project_psd, bool include_springs = true) const;
    // What step() factorises: hessian(x, project_psd, false) with the pinned
    // dofs' rows and columns removed and 1 on their diagonal (so their Newton
    // step is exactly 0). Built much faster than via hessian(): the elements
    // are written straight into a sparsity pattern made once per mesh,
    // instead of sorting ~36 (row, col, value) entries per element every
    // Newton iteration. Tests check that the two agree.
    SparseMatrix constrained_hessian(const Eigen::VectorXd& x, bool project_psd) const;

    // Counts everything that sets a new equilibrium to find (a moved grab, a
    // changed parameter, a suture...). Unchanged = the same problem as before.
    std::uint64_t input_revision() const { return revision_; }
    bool at_rest() const { return converged_; }

    // Smallest/largest current-to-rest area ratio J over all triangles.
    // 1 = undeformed, < 1 compressed, > 1 stretched, <= 0 would be inverted.
    double min_area_ratio() const;
    double max_area_ratio() const;

    // Would moving from `from` to `to` (in a straight line) make a lip node
    // pass right through a lip and end up too deep to be pushed back
    // ("tunnelling")? step() rejects such steps. Public for tests.
    bool tunnels(const Eigen::VectorXd& from, const Eigen::VectorXd& to) const;

private:
    StepInfo solve(int max_iterations);  // step(), working on x_
    struct Element {
        int triangle;                        // index into mesh_.triangles
        std::array<int, 3> v;                // vertex indices
        Eigen::Matrix<double, 3, 2> grad_n;  // row a = gradient of shape function N_a (1/mm)
        double area;                         // rest area, mm^2
    };
    struct Grab {
        // The grabbed patch: p(x) = sum_i weight_i * x_node_i, weights sum to 1.
        std::vector<int> nodes;
        std::vector<double> weights;
        Eigen::Vector2d offset = Eigen::Vector2d::Zero();  // patch centre minus finger position at grab time
        Eigen::Vector2d target = Eigen::Vector2d::Zero();  // finger position + offset
        double radius = 0.0;
        // Which tissue is held, independent of the mesh: rest point X, a point
        // a hair inside its own triangle (which lip, see SutureRecord), and
        // the local deformation when it was grabbed. The patch is the tissue
        // with |F0 (Y - X)| < radius: the jaws closed on what lay under them
        // then, and hold the same tissue however far it is stretched after.
        Eigen::Vector2d rest = Eigen::Vector2d::Zero(), inside = Eigen::Vector2d::Zero();
        Eigen::Matrix2d F0 = Eigen::Matrix2d::Identity();
    };

    // Fill in the patch's nodes and weights on this mesh from its definition
    // (rest, inside, F0, radius). False if that tissue is not on the mesh.
    bool build_patch(Grab& g) const;
    // Triangles connected to `start` that come within `radius` of segment
    // a-b, after mapping rest positions Y to A (Y - origin). Connected through
    // such triangles only, so the other side of an incision is left out
    // unless the incision ends within the radius.
    std::vector<char> triangles_near(int start, const Eigen::Matrix2d& A, const Eigen::Vector2d& origin,
                                     const Eigen::Vector2d& a, const Eigen::Vector2d& b, double radius) const;
    Eigen::Matrix2d deformation_gradient(const Element& e, const Eigen::VectorXd& x) const;
    Eigen::Vector2d grab_point(const Grab& g, const Eigen::VectorXd& x) const;
    // The finger "spring" as a function of the gap r = p - target:
    double grab_energy(const Eigen::Vector2d& r) const;
    Eigen::Vector2d grab_force(const Eigen::Vector2d& r) const;  // d(energy)/dr
    Eigen::Matrix2d grab_stiffness(const Eigen::Vector2d& r) const;
    // One side of a suture: the strip of tissue between needle hole and wound edge.
    struct Bite {
        std::vector<int> nodes;
        std::vector<double> weights;  // sum to 1: the strip's centre is sum w_i x_i
        double depth = 0.0;           // needle hole to wound edge, at rest, mm
        double centre_offset = 0.0;   // strip centre to wound edge, at rest, mm
        MaterialPoint edge;           // the wound edge point W, on the needle's lip (triangle -1: none)
    };
    struct Suture {
        MaterialPoint a, b;        // needle entry and exit (the material points)
        double tightness = 0.0;
        int thread = 0;            // USP size, 0 = unbreakable
        Bite bite_a, bite_b;       // derived from a, b and the mesh
        double rest_length = 0.0;  // derived from the bites and tightness
        bool locked = true;        // tied off (see SutureInfo::locked)
        double pull = 0.0;         // the hand's tension, N
        double slid = 0.0;         // thread drawn through the knot so far, mm
        double grab_L = -1.0;      // loop length when the hand took hold (-1 = not held)
        double grab_slid = 0.0;    // slid then
    };
    Bite build_bite(const MaterialPoint& entry) const;
    void rebuild_suture(Suture& s) const;  // bites + rest length, after any change
    Eigen::Vector2d strip_point(const Bite& b, const Eigen::VectorXd& x) const;
    // Distance at rest from X to the nearest incision, and that nearest point.
    double nearest_cut_point(const Eigen::Vector2d& X, Eigen::Vector2d& W) const;
    // Suture gap r = a(x) - b(x) is linear in x: r = sum_i c_i x_node_i,
    // with +weights of strip a and -weights of strip b.
    void suture_terms(const Suture& s, std::vector<int>& nodes, std::vector<double>& coeffs) const;
    // The thread as a function of the gap vector r = a - b, tied to length L
    // and pulled by the hand with tension P (0 = not pulled):
    double suture_energy(const Eigen::Vector2d& r, double L, double P = 0.0) const;
    Eigen::Vector2d suture_force(const Eigen::Vector2d& r, double L, double P = 0.0) const;      // dE/dr
    Eigen::Matrix2d suture_stiffness(const Eigen::Vector2d& r, double L, double P = 0.0) const;  // d2E/dr2
    // The ratchet: shorten a pulled stitch's loop to the length the pull has
    // drawn it to (the knot holds it there).
    void ratchet(Suture& s);
    // Set the tied loop length L, by way of the tightness that gives it.
    void set_loop_length(Suture& s, double L) const;
    // Snap one suture now (it is removed and reported).
    void snap_suture(int id);
    Eigen::Vector2d point_at(const MaterialPoint& p, const Eigen::VectorXd& x) const;
    bool valid(const MaterialPoint& p) const;
    void apply_pins();
    // One element's 6x6 stiffness block (nodal coordinates x0 y0 x1 y1 x2 y2).
    Eigen::Matrix<double, 6, 6> element_hessian(const Element& e, const Eigen::VectorXd& x, bool project_psd) const;
    // Everything in the Hessian that is not an element or a tether: grabs
    // (optional), sutures and lip contact, appended as (row, col, value).
    void coupling_triplets(const Eigen::VectorXd& x, bool project_psd, bool include_springs,
                           std::vector<Eigen::Triplet<double>>& trip) const;

    // Solver workspace that step() keeps between iterations and frames: the
    // Hessian's sparsity pattern and the sparse factorisation's "symbolic"
    // part (fill-reducing ordering, elimination tree), which depend only on
    // which entries are non-zero, not on their values. A cache, not state:
    // a copy of the Simulation starts with an empty one. (Defined in the .cpp,
    // which keeps Eigen's sparse Cholesky header out of this one.)
    struct SolverCache {
        struct Impl;
        std::unique_ptr<Impl> impl;
        SolverCache();
        ~SolverCache();
        SolverCache(const SolverCache&);
        SolverCache& operator=(const SolverCache&);
        Impl& get() const { return *impl; }
    };
    SolverCache cache_;
    double max_node_force(const Eigen::VectorXd& g) const;
    // The material law of one element, with prestretch and fibres included:
    // energy density, first Piola stress, stiffness, as functions of F.
    void update_material();
    // k: the element's index in elements_, to reuse its wrinkling state
    // (relaxed_state); -1 for a one-off evaluation (no cache).
    double element_energy_density(const Eigen::Matrix2d& F, int k = -1) const;
    Eigen::Matrix2d element_piola(const Eigen::Matrix2d& F, int k = -1) const;
    membrane::Mat4 element_stiffness(const Eigen::Matrix2d& F, int k = -1) const;
    const membrane::RelaxedState& relaxed_state(int k, const Eigen::Matrix2d& Fe) const;
    struct RelaxCacheEntry {
        Eigen::Matrix2d Fe = Eigen::Matrix2d::Constant(std::numeric_limits<double>::quiet_NaN());  // never matches
        std::uint64_t generation = 0;
        membrane::RelaxedState state;
    };
    mutable std::vector<RelaxCacheEntry> relax_cache_;  // per element (sized with elements_)
    std::uint64_t material_generation_ = 1;             // ++ whenever update_material() runs
    double tether_weight(int node) const;  // node area x undermining reduction

    // Lip contact (see the Contact section of simulation.cpp).
    struct LipSegment {
        int u, v;  // oriented: the tissue lies on the left of u -> v
    };
    struct ContactPair {
        int node;     // a lip node inside skin that is not its own...
        int segment;  // ...nearest to a point inside this lip segment (index into lip_segments_)...
        int vertex;   // ...or to this lip vertex (then segment = -1)
        double gap;   // minus the depth of the overlap, mm (< 0)
    };
    // How the lips are being handled (see "Freeing tangled lips"):
    enum class Lips {
        Contact,  // they press on each other (the normal state)
        Lifted,   // a flap on its way to a new suture, held clear of the skin
        Freeing,  // overlapping skin is being pushed apart
    };
    Lips lips_ = Lips::Contact;
    bool sorting_lips_ = false;
    double rest_tolerance_ = 1e-8;
    int free_attempts_ = 0;       // since the last change
    int free_iterations_ = 0;     // in this attempt
    double free_pressure_ = 0.0;  // MPa
    double free_overlap_ = 0.0;   // overlapped lip length at the last iteration, mm
    void set_lips(Lips mode);
    // The skin will travel to a far-off suture: lift it over what lies between.
    void lift_if_far(const Suture& s);
    // Adds the force that pushes overlapping skin apart to the gradient g;
    // returns the length of lip lying on other skin, mm.
    double overlap_gradient(const Eigen::VectorXd& x, double pressure, Eigen::VectorXd& g) const;
    // The single place that decides which lip nodes touch which segments, so
    // energy, gradient and Hessian always agree.
    const std::vector<ContactPair>& contact_pairs(const Eigen::VectorXd& x) const;  // cached
    std::vector<ContactPair> find_contact_pairs(const Eigen::VectorXd& x) const;
    double contact_weight(int node) const;  // k_c h l / 2: the pair's penalty stiffness, N/mm
    // A pair's gap and its derivatives; fills the node indices.
    void pair_gap(const ContactPair& c, const Eigen::VectorXd& x, int nodes[3], contact::Vec6* grad,
                  contact::Mat6* hess) const;

    TriMesh mesh_;
    TissueParams params_;
    GrabParams grab_params_;
    SutureParams suture_params_;
    ContactParams contact_params_;
    std::vector<Element> elements_;
    Eigen::VectorXd rest_;       // X, the rest positions as a dof vector
    Eigen::VectorXd x_;          // current positions, as shown
    Eigen::VectorXd solved_;     // the solver's positions while others are shown (else empty)
    Eigen::VectorXd node_area_;  // lumped area per node (1/3 of each adjacent triangle)
    std::vector<std::vector<int>> neighbours_;  // vertex -> vertices sharing an edge
    std::vector<std::vector<int>> vertex_elements_;  // vertex -> indices into elements_
    TriangleLocator rest_locator_;                   // point -> triangle, rest shape
    // Markings mapped to material points, keyed by a hash of the polyline
    // (the polyline itself is kept to rule out collisions). A new mesh means
    // a new Simulation, so the cache never outlives its mesh.
    struct PolylineCacheEntry {
        std::vector<Eigen::Vector2d> rest;
        double max_step = 0.0;
        std::vector<std::vector<MaterialPoint>> pieces;
    };
    mutable std::map<std::uint64_t, PolylineCacheEntry> polyline_cache_;
    std::vector<int> boundary_nodes_;           // outer border only (incision lips are free)
    std::vector<char> fixed_;    // per dof: 1 = pinned (char, not bool: see .cpp)
    Eigen::VectorXd undermining_;  // per node, 0..1
    Eigen::Matrix2d prestretch_ = Eigen::Matrix2d::Identity();  // G: natural -> rest (in vivo)
    membrane::Mat4 prestretch_vec_ = membrane::Mat4::Identity();  // vec(F G) = (G^T (x) I) vec(F)
    membrane::Fibres fibres_;
    membrane::Material material_;  // mu, b and fibres together, for the wrinkling relaxation
    std::map<int, Grab> grabs_;
    std::map<int, Suture> sutures_;
    int next_suture_id_ = 1;
    std::vector<SutureBreak> suture_breaks_;  // snapped, not yet collected
    // Find the material point at rest position X on the side of `inside`.
    bool locate_rest(const Eigen::Vector2d& X, const Eigen::Vector2d& inside, MaterialPoint& out) const;
    // At equilibrium: snap the one most overloaded suture, if any (true if one did).
    bool snap_overloaded_suture();
    std::map<Edge, int> lip_triangle_;  // incision lip edge -> the one triangle using it
    std::vector<LipSegment> lip_segments_;
    std::vector<int> lip_nodes_;        // every vertex on a lip
    Eigen::VectorXd lip_length_;        // per vertex: its share of lip length at rest, mm
    // Cache of contact_pairs(): the positions last asked about, and their pairs.
    // ("mutable": may change inside const functions; it is not part of the state.)
    mutable bool pairs_valid_ = false;
    mutable Eigen::VectorXd pairs_x_;
    mutable std::vector<ContactPair> pairs_;
    double mean_edge_ = 1.0;     // mm, sets the force scale
    double max_edge_ = 1.0;      // mm, the longest edge at rest: sets the step clamp
    std::vector<Edge> edges_;    // every edge once
    std::vector<std::array<int, 3>> triangle_neighbours_;  // across each edge (k, k+1), -1 = none
    std::uint64_t revision_ = 0;

    bool converged_ = false;
    StepInfo last_info_;
    // Something changed (a parameter, a grab, a suture...): there is a new
    // equilibrium to find, and the watch on the solver's progress restarts.
    void wake() {
        ++revision_;
        converged_ = false;
        stall_best_ = std::numeric_limits<double>::infinity();
        stall_count_ = 0;
        free_attempts_ = 0;
    }
    // Progress watch: the smallest residual seen since the last change, and
    // the iterations since it last fell by a tenth. A solve that stops making
    // progress (contact can make the energy kinked, so a line search keeps
    // finding minute steps) is declared stalled instead of spending every
    // frame on it.
    double stall_best_ = std::numeric_limits<double>::infinity();
    int stall_count_ = 0;
};

}  // namespace skinsim
