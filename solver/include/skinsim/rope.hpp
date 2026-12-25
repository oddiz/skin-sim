// A thread, simulated with position-based dynamics (PBD).
//
// The suture's mechanics (simulation.hpp) only need the loop's length and
// tension. This is the thread you *see*: it hangs loose, drapes onto the skin,
// runs through the knot as it is pulled, and lifts where the finger holds it.
// The coupling is one way: the rope follows the tissue (its ends sit in the
// needle holes) but never pushes on it, so the membrane stays the only thing
// that decides how the skin moves (and stays checkable against FEM codes).
//
// PBD in short: each step, every particle moves by its velocity plus gravity
// (a guess), then the constraints are enforced by moving particles directly,
// a few rounds over all of them (Gauss-Seidel iterations): each segment back
// to its length, a little straightening at each bend (the thread's stiffness),
// nothing below the skin. The velocity is whatever movement resulted. There is
// no stiffness matrix and no time step limit, so it never explodes; stiffness
// comes from the iteration count instead. Muller et al., "Position Based
// Dynamics", 2006, is the classic description.
//
// Coordinates: x, y on the sheet (mm, the solver's frame) and z = height above
// the skin (mm). The skin is the plane z = 0.
#pragma once

#include <array>
#include <vector>

#include <Eigen/Core>

namespace skinsim {

struct RopeParams {
    double radius = 0.15;       // thread radius, mm (a 4-0 nylon is ~0.15 mm across; this only sets the clearance)
    // Towards the skin, mm/s^2. Less than real gravity (9810): a thread this
    // thin is held back by the air, and in the app it should fall, not drop.
    double gravity = 3000.0;
    double damping = 0.015;     // fraction of the velocity lost per substep (air, and the thread's own friction)
    double bending = 0.35;      // 0..1: how hard each bend is straightened per iteration (monofilament "memory")
    double friction = 0.35;     // 0..1: sideways speed lost per substep where the thread lies on the skin
    // Constraint rounds per substep, and the longest substep (a frame is
    // taken in as many as it needs). Many short substeps with few rounds
    // each beat few long ones with many rounds: what gravity stretches the
    // thread by in one substep shrinks with its length squared.
    int iterations = 6;
    double max_dt = 1.0 / 240.0;
};

class Rope {
public:
    explicit Rope(const RopeParams& params = RopeParams{}) : params_(params) {}

    int add_particle(const Eigen::Vector3d& p);
    // A segment between two particles with a rest length (mm). Returns its index.
    int add_segment(int i, int j, double rest_length);
    void set_rest_length(int segment, double rest_length);
    double rest_length(int segment) const { return segments_[segment].rest; }
    // Three consecutive particles i - j - k (segments i-j and j-k must exist
    // already): the bend at j resists.
    void add_bend(int i, int j, int k);
    // A pinned particle sits on its target (moved there each step); unpin
    // to let it go (it keeps the velocity it was moved with).
    void pin(int i, const Eigen::Vector3d& target);
    void unpin(int i);
    bool pinned(int i) const { return pinned_[i] != 0; }

    // Advance by dt seconds.
    void step(double dt);

    int particle_count() const { return static_cast<int>(x_.size()); }
    const Eigen::Vector3d& position(int i) const { return x_[i]; }
    void set_position(int i, const Eigen::Vector3d& p);  // teleport (no velocity)
    // Largest speed of any particle during the last step, mm/s (to tell it has settled).
    double max_speed() const { return max_speed_; }
    const RopeParams& params() const { return params_; }
    RopeParams& params() { return params_; }

private:
    struct Segment {
        int i, j;
        double rest;
    };
    void substep(double dt);
    RopeParams params_;
    std::vector<Eigen::Vector3d> x_, prev_, target_;
    std::vector<char> pinned_;
    std::vector<Segment> segments_;
    struct Bend {
        int i, k;          // the particles either side of the bend
        int seg_a, seg_b;  // its two segments
    };
    std::vector<Bend> bends_;
    double max_speed_ = 0.0;
};

// The thread of one stitch, laid out round its knot:
//
//    short tail ---- knot ---- long tail (the end the finger pulls)
//                   /    \
//          loop A  /      \  loop B
//                 /        \
//       entry hole A        exit hole B      (then under the skin, not drawn)
//
// Four strands start at the knot particle. The two loop strands end in the
// needle holes (pinned there, following the skin). Their lengths come from the
// mechanics: the distance between the holes plus the loop's slack, split so the
// knot sits off the incision line, towards the entry. As the thread is pulled
// through the knot, the loop shortens and the long tail grows by the same
// amount of thread. Until the knot is tied, the long tail's end lies at the exit
// hole: where the hand let go of the needle, so it can take hold of the thread
// again without moving. Once the knot is locked the tails are trimmed short
// (ears), both on the same side of the stitch, as a square knot leaves them.
class SutureThread {
public:
    struct Input {
        Eigen::Vector2d hole_a, hole_b;  // needle entry / exit, current, mm
        double slack = 0.0;              // the loop's slack, mm (SutureInfo::slack)
        double slid = 0.0;               // thread drawn through the knot so far, mm
        bool locked = false;             // knot tied off: tails trimmed
        bool held = false;               // the finger holds the long tail's end...
        Eigen::Vector3d hold;            // ...here (x, y on the sheet, z = height)
    };

    // How much longer the drawn loop is than its mechanical slack: the
    // mechanical slack of a loose throw is ~1-3 mm, which hardly shows.
    static constexpr double kSlackShown = 2.0;
    static constexpr double kKnotAt = 0.35;      // knot position along the loop, from the entry
    static constexpr double kShortTail = 4.0;    // mm
    static constexpr double kLongTail = 7.0;     // mm, before any thread is drawn through
    static constexpr double kMaxLongTail = 30.0; // mm
    static constexpr double kEar = 1.6;          // trimmed tails, mm

    SutureThread(const Input& in, const RopeParams& params = RopeParams{});

    void update(const Input& in, double dt);

    // For drawing: the loop from hole A through the knot to hole B, and the
    // tails from the short tail's end through the knot to the long tail's end.
    std::vector<Eigen::Vector3d> loop() const;
    std::vector<Eigen::Vector3d> tails() const;
    Eigen::Vector3d knot() const { return rope_.position(knot_); }
    Eigen::Vector3d tail_end() const { return rope_.position(long_.back()); }
    double long_tail_length() const;  // its current rest length, mm (while held: knot to finger)
    const Rope& rope() const { return rope_; }

private:
    std::vector<int> make_strand(const Eigen::Vector3d& from, const Eigen::Vector3d& to, int segments);
    std::vector<Eigen::Vector3d> joined(const std::vector<int>& first, const std::vector<int>& second) const;

    Rope rope_;
    int knot_ = 0;
    // Particle indices, each starting at the knot; and the segment indices of each.
    std::vector<int> loop_a_, loop_b_, short_, long_;
    std::vector<std::vector<int>> segments_of_;  // per strand (0 loop_a, 1 loop_b, 2 short, 3 long)
    bool was_held_ = false;
    bool was_locked_ = false;
};

}  // namespace skinsim
