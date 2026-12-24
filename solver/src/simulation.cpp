#include "skinsim/simulation.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <iterator>
#include <limits>
#include <map>
#include <set>

#include <Eigen/LU>  // provides Matrix::inverse(); Eigen/Core only declares it

#include "skinsim/contact.hpp"
#include "skinsim/cuts.hpp"  // point_segment_distance
#include "skinsim/material.hpp"
#include "skinsim/mesh.hpp"
#include "block_ldlt.hpp"
#include "parallel.hpp"

namespace skinsim {

namespace {

// Freeing tangled lips.
constexpr double kTangleDepth = 0.1;  // mm: deeper than any pressed lip (5 MPa at the default stiffness)
constexpr int kFreeAttempts = 2;      // per change of the problem
constexpr int kFreeIterations = 80;   // per attempt
constexpr double kLiftDistance = 1.0; // mm the edges still have to travel to a new suture

constexpr double kInf = std::numeric_limits<double>::infinity();

// Newton safeguards.
constexpr double kMaxStepFraction = 0.5;  // max node move per iteration, in (longest) edge lengths
constexpr double kMaxEdgeChange = 0.7;    // max change of an edge per iteration, relative to its length
constexpr double kArmijo = 1e-4;          // required fraction of predicted energy decrease
constexpr int kMaxLineSearchCuts = 30;    // 2^-30: the step is effectively zero by then
constexpr int kStallIterations = 60;      // without the residual falling by a tenth: stalled
// Below this relative size, energy differences are dominated by rounding (see step()).
constexpr double kEnergyRoundoff = 1e-12;

// Replace NaN or values below lo by lo. See mesh.cpp for why it's written this way.
double at_least(double x, double lo) { return (x >= lo) ? x : lo; }

TissueParams sanitized(TissueParams p) {
    // Tiny positive floors instead of zero keep the stiffness matrix
    // invertible; at these values the material is effectively absent.
    p.shear_modulus = at_least(p.shear_modulus, 1e-9);
    p.thickness = at_least(p.thickness, 1e-3);
    p.tether_stiffness = at_least(p.tether_stiffness, 0.0);
    // Stiffening is capped: beyond ~100 the exponential overflows at strains
    // of a few percent, and no tissue is that extreme.
    p.stiffening = std::min(at_least(p.stiffening, 0.0), 100.0);
    if (!std::isfinite(p.fibre_angle)) p.fibre_angle = 0.0;
    p.fibre_stiffness = std::min(at_least(p.fibre_stiffness, 0.0), 100.0);
    p.fibre_nonlinearity = std::min(at_least(p.fibre_nonlinearity, 0.0), 100.0);
    p.fibre_dispersion = std::min(at_least(p.fibre_dispersion, 0.0), 1.0 / 3.0);
    // Prestretch between 0.5 and 2: beyond that it is not skin any more.
    p.prestretch_along = std::min(at_least(p.prestretch_along, 0.5), 2.0);
    p.prestretch_across = std::min(at_least(p.prestretch_across, 0.5), 2.0);
    p.undermined_tether = std::min(at_least(p.undermined_tether, 0.0), 1.0);
    p.wrinkling = std::min(at_least(p.wrinkling, 0.0), 0.99);
    return p;
}

SutureParams sanitized(SutureParams p) {
    // Capped so a typo can't wreck the conditioning of the stiffness matrix.
    p.stiffness = std::min(at_least(p.stiffness, 1e-6), 1e4);
    p.strip_width = std::min(at_least(p.strip_width, 0.05), 20.0);
    p.loose_slack = std::min(at_least(p.loose_slack, 0.0), 10.0);
    return p;
}

ContactParams sanitized(ContactParams p) {
    // Too soft and the lips sink into each other; too stiff and the stiffness
    // matrix becomes badly conditioned (contact springs dwarf the skin).
    p.stiffness = std::min(at_least(p.stiffness, 1e-3), 1e3);
    return p;
}

GrabParams sanitized(GrabParams p) {
    p.radius = at_least(p.radius, 0.0);
    p.stiffness = at_least(p.stiffness, 1e-9);
    p.max_force = at_least(p.max_force, 1e-9);  // +infinity passes through: "unlimited"
    return p;
}

// Smooth bell-shaped weight for nodes in a grab patch: 1 at the centre,
// falling to 0 (with zero slope) at distance r. A hard cut-off would make the
// grab jumpy as nodes enter/leave the patch on slightly different clicks.
double patch_kernel(double distance, double radius) {
    const double s = distance / radius;
    if (s >= 1.0) return 0.0;
    const double t = 1.0 - s * s;
    return t * t;
}

// A material point's rest position X, and a point nudged a hair from X into
// its own triangle (towards the centroid). On an incision both lips share X;
// the nudged point lies on the correct lip.
void rest_and_inside(const TriMesh& mesh, const Eigen::VectorXd& rest, const Eigen::Vector2d& X, int triangle,
                     Eigen::Vector2d& inside) {
    const Triangle& t = mesh.triangles[triangle];
    const Eigen::Vector2d centroid =
        (rest.segment<2>(2 * t[0]) + rest.segment<2>(2 * t[1]) + rest.segment<2>(2 * t[2])) / 3.0;
    inside = X + 1e-3 * (centroid - X);
}

}  // namespace

Simulation::Simulation(TriMesh mesh) : mesh_(std::move(mesh)) {
    // std::move hands over the mesh's memory instead of copying it.
    const int n = mesh_.vertex_count();
    rest_ = Eigen::Map<const Eigen::VectorXd>(mesh_.rest_positions.data(), 2 * n);
    x_ = rest_;
    node_area_ = Eigen::VectorXd::Zero(n);

    // Precompute everything about each triangle that depends only on its rest
    // shape, so the per-iteration work is as small as possible.
    elements_.reserve(mesh_.triangles.size());
    for (int ti = 0; ti < mesh_.triangle_count(); ++ti) {
        const Triangle& t = mesh_.triangles[ti];
        const Eigen::Vector2d X0 = mesh_.rest_positions.col(t[0]);
        const Eigen::Vector2d X1 = mesh_.rest_positions.col(t[1]);
        const Eigen::Vector2d X2 = mesh_.rest_positions.col(t[2]);

        // Dm: the triangle's two edge vectors at rest, as columns.
        Eigen::Matrix2d Dm;
        Dm.col(0) = X1 - X0;
        Dm.col(1) = X2 - X0;
        const double area = 0.5 * Dm.determinant();
        if (!(area > 1e-12)) continue;  // skip degenerate triangles (none on a grid)

        // Linear triangle: inside the element, position is interpolated by the
        // shape functions N0, N1, N2 (the barycentric coordinates). Their
        // gradients are constant over the triangle, so F is constant per
        // element too: F = sum_a x_a (grad N_a)^T. The gradients come from Dm^-1.
        const Eigen::Matrix2d Dinv = Dm.inverse();
        Element e;
        e.triangle = ti;
        e.v = t;
        e.area = area;
        e.grad_n.row(1) = Dinv.row(0);
        e.grad_n.row(2) = Dinv.row(1);
        e.grad_n.row(0) = -(Dinv.row(0) + Dinv.row(1));  // shape functions sum to 1
        elements_.push_back(e);

        for (int a = 0; a < 3; ++a) node_area_[t[a]] += area / 3.0;
    }

    relax_cache_.assign(elements_.size(), RelaxCacheEntry{});
    rest_locator_ = TriangleLocator(mesh_.rest_positions, mesh_.triangles);
    vertex_elements_.assign(n, {});
    for (int ei = 0; ei < static_cast<int>(elements_.size()); ++ei)
        for (int v : elements_[ei].v) vertex_elements_[v].push_back(ei);

    edges_ = unique_edges(mesh_);
    neighbours_.assign(n, {});
    double total = 0.0;
    max_edge_ = 0.0;
    for (const Edge& e : edges_) {
        const double length = (mesh_.rest_positions.col(e[1]) - mesh_.rest_positions.col(e[0])).norm();
        total += length;
        max_edge_ = std::max(max_edge_, length);
        neighbours_[e[0]].push_back(e[1]);
        neighbours_[e[1]].push_back(e[0]);
    }
    if (!edges_.empty()) mean_edge_ = total / static_cast<double>(edges_.size());
    triangle_neighbours_.assign(mesh_.triangle_count(), {-1, -1, -1});
    std::map<Edge, std::array<int, 2>> first_use;  // edge -> (triangle, side) seen first
    for (int t = 0; t < mesh_.triangle_count(); ++t)
        for (int k = 0; k < 3; ++k) {
            const int a = mesh_.triangles[t][k], b = mesh_.triangles[t][(k + 1) % 3];
            const auto [it, is_new] = first_use.insert({a < b ? Edge{a, b} : Edge{b, a}, {t, k}});
            if (is_new) continue;
            triangle_neighbours_[t][k] = it->second[0];
            triangle_neighbours_[it->second[0]][it->second[1]] = t;
        }

    // Boundary edges are the outer border plus the incision lips. Only the
    // outer border is pinned; the lips must be free to gape.
    const std::set<Edge> lips(mesh_.cut_edges.begin(), mesh_.cut_edges.end());
    for (const Edge& e : boundary_edges(mesh_)) {
        if (lips.count(e)) continue;
        boundary_nodes_.push_back(e[0]);
        boundary_nodes_.push_back(e[1]);
    }
    std::sort(boundary_nodes_.begin(), boundary_nodes_.end());
    boundary_nodes_.erase(std::unique(boundary_nodes_.begin(), boundary_nodes_.end()),
                          boundary_nodes_.end());

    // std::vector<bool> is a special space-saving type with surprising
    // behaviour in C++, so a vector of char is the usual workaround.
    fixed_.assign(2 * n, 0);
    undermining_ = Eigen::VectorXd::Zero(n);
    params_ = sanitized(params_);
    update_material();
    apply_pins();

    // Which triangle each lip edge belongs to (exactly one: it's a boundary
    // edge). Sutures attach to the lips through these triangles. The same
    // triangle tells which side of the edge is tissue: triangles are
    // counter-clockwise, so walking a -> b in the triangle's own order, its
    // inside is on the left. Contact needs exactly that orientation.
    lip_length_ = Eigen::VectorXd::Zero(n);
    for (int ti = 0; ti < mesh_.triangle_count(); ++ti) {
        const Triangle& t = mesh_.triangles[ti];
        for (int k = 0; k < 3; ++k) {
            const int a = t[k], b = t[(k + 1) % 3];
            const Edge e = a < b ? Edge{a, b} : Edge{b, a};
            if (!lips.count(e)) continue;
            lip_triangle_[e] = ti;
            lip_segments_.push_back({a, b});
            // Each end of a lip edge carries half of its length.
            const double half = 0.5 * (rest_.segment<2>(2 * b) - rest_.segment<2>(2 * a)).norm();
            lip_length_[a] += half;
            lip_length_[b] += half;
        }
    }
    for (int v = 0; v < n; ++v)
        if (lip_length_[v] > 0.0) lip_nodes_.push_back(v);
}

void Simulation::set_params(const TissueParams& params) {
    const TissueParams p = sanitized(params);
    const bool pins_changed = p.pin_boundary != params_.pin_boundary;
    params_ = p;
    update_material();
    if (pins_changed) apply_pins();
    wake();  // new parameters -> new equilibrium to find
}

// ---------------------------------------------------------------------------
// Material law with prestretch and fibres
// ---------------------------------------------------------------------------
//
// Prestretch: the rest mesh is skin as it is in the body (in vivo). Its
// natural, unloaded shape is smaller: X_rest = G X_natural, with
//   G = R diag(lambda_along, lambda_across) R^T,  R = rotation to the RSTL.
// The skin's elastic stretch is measured from the natural shape, so it is
//   F_e = F G      (F: rest -> current, G: natural -> rest).
// At rest F = I and F_e = G: the skin is under tension even though nothing
// moved. With the border pinned and no cuts that tension is in equilibrium;
// a cut releases it and the lips gape.
//
// The energy per rest volume is W(F_e) (incompressible: the natural and rest
// volumes are equal). By the chain rule
//   P = dW/dF = P_e(F_e) G^T,      K = M^T K_e(F_e) M,  M = G^T (x) I,
// since vec(F G) = (G^T (x) I) vec(F) ("(x)" = Kronecker product).
// With G = I and no fibres this is exactly the plain isotropic material.

void Simulation::update_material() {
    const double a = params_.fibre_angle * 3.14159265358979323846 / 180.0;
    Eigen::Matrix2d R;
    R << std::cos(a), -std::sin(a), std::sin(a), std::cos(a);
    prestretch_ = R * Eigen::Vector2d(params_.prestretch_along, params_.prestretch_across).asDiagonal() * R.transpose();
    // Kronecker product G^T (x) I2, written out: block (j, l) = G(l, j) * I2.
    prestretch_vec_.setZero();
    for (int j = 0; j < 2; ++j)
        for (int l = 0; l < 2; ++l)
            for (int i = 0; i < 2; ++i) prestretch_vec_(i + 2 * j, i + 2 * l) = prestretch_(l, j);

    fibres_.k1 = params_.fibre_stiffness;
    fibres_.k2 = params_.fibre_nonlinearity;
    fibres_.kappa = params_.fibre_dispersion;
    // G maps the RSTL direction onto itself (it is a principal direction of
    // G), so the fibre direction is the same in the natural and rest shapes.
    fibres_.direction = Eigen::Vector2d(std::cos(a), std::sin(a));
    material_.mu = params_.shear_modulus;
    material_.b = params_.stiffening;
    material_.fibres = fibres_;
    ++material_generation_;  // cached wrinkling states were for the old material
}

// Wrinkling blends the plain energy W with the relaxed (tension-field) energy
// W_rel of wrinkling.hpp:  W_mix = (1 - r) W + r W_rel,  r = params_.wrinkling.
// Where the skin is taut W_rel = W, so nothing changes; under compression only
// the fraction 1 - r of the flat membrane's resistance is left. That remainder
// keeps W's barrier against squashing an element flat (1/J^2 -> infinity),
// which W_rel alone lacks (crumpled skin can fold over itself; a 2D sheet must not).
// Stress and stiffness blend the same way (derivatives are linear).

// The relaxed (wrinkling) state of element k deformed by Fe, from the cache
// when the same element was last asked about at exactly the same Fe with the
// same material. Newton asks for energy, stress and stiffness at the same
// positions in turn (line search, then gradient, then Hessian), and solving
// for the wrinkles is the costliest part of each, so this saves two solves
// out of three. Exact: a hit means identical input, so an identical answer.
const membrane::RelaxedState& Simulation::relaxed_state(int k, const Eigen::Matrix2d& Fe) const {
    RelaxCacheEntry& c = relax_cache_[k];
    if (c.generation != material_generation_ || !(c.Fe == Fe)) {
        c.state = membrane::relax(Fe, material_);
        c.Fe = Fe;
        c.generation = material_generation_;
    }
    return c.state;
}

double Simulation::element_energy_density(const Eigen::Matrix2d& F, int k) const {
    const Eigen::Matrix2d Fe = F * prestretch_;
    double W = membrane::energy_density(Fe, params_.shear_modulus, params_.stiffening);
    if (W == kInf) return kInf;
    W += membrane::fibre_energy_density(Fe, fibres_);
    const double r = params_.wrinkling;
    if (r > 0.0) {
        const double W_rel = k >= 0 ? membrane::relaxed_energy_density(relaxed_state(k, Fe), material_)
                                    : membrane::relaxed_energy_density(Fe, material_);
        W += r * (W_rel - W);
    }
    return W;
}

Eigen::Matrix2d Simulation::element_piola(const Eigen::Matrix2d& F, int k) const {
    const Eigen::Matrix2d Fe = F * prestretch_;
    Eigen::Matrix2d Pe =
        membrane::first_piola(Fe, params_.shear_modulus, params_.stiffening) + membrane::fibre_piola(Fe, fibres_);
    const double r = params_.wrinkling;
    if (r > 0.0) {
        const Eigen::Matrix2d P_rel = k >= 0 ? membrane::relaxed_piola(Fe, relaxed_state(k, Fe), material_)
                                             : membrane::relaxed_piola(Fe, material_);
        Pe += r * (P_rel - Pe);
    }
    return Pe * prestretch_.transpose();
}

membrane::Mat4 Simulation::element_stiffness(const Eigen::Matrix2d& F, int k) const {
    const Eigen::Matrix2d Fe = F * prestretch_;
    membrane::Mat4 Ke =
        membrane::stiffness(Fe, params_.shear_modulus, params_.stiffening) + membrane::fibre_stiffness(Fe, fibres_);
    const double r = params_.wrinkling;
    if (r > 0.0) {
        const membrane::Mat4 K_rel = k >= 0 ? membrane::relaxed_stiffness(Fe, relaxed_state(k, Fe), material_)
                                            : membrane::relaxed_stiffness(Fe, material_);
        Ke += r * (K_rel - Ke);
    }
    return prestretch_vec_.transpose() * Ke * prestretch_vec_;
}

double Simulation::tether_weight(int node) const {
    return node_area_[node] * (1.0 - undermining_[node] * (1.0 - params_.undermined_tether));
}

void Simulation::set_undermining(const Eigen::VectorXd& u) {
    if (u.size() != undermining_.size()) return;
    undermining_ = u.cwiseMax(0.0).cwiseMin(1.0);
    wake();
}

Eigen::Vector2d Simulation::rest_position_of(const MaterialPoint& p) const {
    return valid(p) ? point_at(p, rest_) : Eigen::Vector2d::Zero();
}

bool Simulation::current_position_at_rest(const Eigen::Vector2d& X, Eigen::Vector2d& out) const {
    MaterialPoint p;
    p.triangle = rest_locator_.locate(X, &p.weights, 1e-9);
    if (p.triangle < 0) return false;
    out = point_at(p, x_);
    return true;
}

void Simulation::set_grab_params(const GrabParams& params) {
    grab_params_ = sanitized(params);
    wake();
}

void Simulation::set_suture_params(const SutureParams& params) {
    const SutureParams p = sanitized(params);
    const bool strips_changed = p.strip_width != suture_params_.strip_width;
    // Switching snapping on must re-check sutures that are already overloaded.
    if (p.can_break != suture_params_.can_break) wake();
    suture_params_ = p;
    if (strips_changed)
        for (auto& [id, su] : sutures_) rebuild_suture(su);
    wake();
}

void Simulation::set_contact_params(const ContactParams& params) {
    contact_params_ = sanitized(params);
    pairs_valid_ = false;
    wake();
}

void Simulation::apply_pins() {
    std::fill(fixed_.begin(), fixed_.end(), 0);
    if (!params_.pin_boundary) return;
    for (int v : boundary_nodes_) {
        fixed_[2 * v] = fixed_[2 * v + 1] = 1;
        x_.segment<2>(2 * v) = rest_.segment<2>(2 * v);  // pinned nodes sit at rest
        if (solved_.size() > 0) solved_.segment<2>(2 * v) = rest_.segment<2>(2 * v);
    }
}

void Simulation::set_dofs(const Eigen::VectorXd& x) {
    if (x.size() == x_.size()) {
        x_ = x;
        solved_.resize(0);
    }
    apply_pins();
    wake();
}

void Simulation::show(const Eigen::VectorXd& shape) {
    if (shape.size() == x_.size()) {
        if (solved_.size() == 0) solved_ = x_;
        x_ = shape;
    } else if (solved_.size() > 0) {
        x_ = solved_;
        solved_.resize(0);
    }
}

void Simulation::reset() {
    x_ = rest_;
    solved_.resize(0);
    grabs_.clear();
    wake();
}

// ---------------------------------------------------------------------------
// Grabs
// ---------------------------------------------------------------------------

std::vector<char> Simulation::triangles_near(int start, const Eigen::Matrix2d& A, const Eigen::Vector2d& origin,
                                             const Eigen::Vector2d& a, const Eigen::Vector2d& b, double radius) const {
    std::vector<char> near(mesh_.triangle_count(), 0);
    near[start] = 1;
    std::vector<int> queue{start};
    for (size_t qi = 0; qi < queue.size(); ++qi) {
        const Triangle& t = mesh_.triangles[queue[qi]];
        for (int k = 0; k < 3; ++k) {
            const int next = triangle_neighbours_[queue[qi]][k];
            if (next < 0 || near[next]) continue;
            // Step across an edge only where the edge itself is within the radius.
            const Eigen::Vector2d p = A * (rest_.segment<2>(2 * t[k]) - origin);
            const Eigen::Vector2d q = A * (rest_.segment<2>(2 * t[(k + 1) % 3]) - origin);
            if (segment_segment_distance(p, q, a, b) >= radius) continue;
            near[next] = 1;
            queue.push_back(next);
        }
    }
    return near;
}

// The patch is found by sampling the jaws' disc densely: each sample finds its
// triangle and shares its weight among the corners by its barycentric
// coordinates (the "consistent load", as for a suture's bite, see build_bite).
// The pull is then the same distributed force on every mesh, however coarse or
// graded, and it stays the same when the skin is re-meshed while held.
bool Simulation::build_patch(Grab& g) const {
    MaterialPoint centre;
    if (!locate_rest(g.rest, g.inside, centre)) return false;
    std::map<int, double> load;  // node -> weight
    double total = 0.0;
    if (g.radius > 0.0) {
        const Eigen::Vector2d zero = Eigen::Vector2d::Zero();
        const std::vector<char> near = triangles_near(centre.triangle, g.F0, g.rest, zero, zero, g.radius);
        const Eigen::Matrix2d to_rest = g.F0.inverse();
        constexpr int n = 12;  // samples along a radius
        const double ds = g.radius / n;
        for (int j = -n; j < n; ++j)
            for (int i = -n; i < n; ++i) {
                const Eigen::Vector2d q((i + 0.5) * ds, (j + 0.5) * ds);
                const double k = patch_kernel(q.norm(), g.radius);
                if (k <= 0.0) continue;
                Eigen::Vector3d w;
                const int t = rest_locator_.locate(g.rest + to_rest * q, &w);
                if (t < 0 || !near[t]) continue;  // off the skin, or across an incision
                for (int c = 0; c < 3; ++c) load[mesh_.triangles[t][c]] += k * w[c];
                total += k;
            }
    }
    if (!(total > 0.0)) {
        // A point grab: the containing triangle, weighted barycentrically.
        for (int c = 0; c < 3; ++c) load[mesh_.triangles[centre.triangle][c]] += centre.weights[c];
        total = 1.0;
    }
    g.nodes.clear();
    g.weights.clear();
    for (const auto& [node, w] : load) {
        g.nodes.push_back(node);
        g.weights.push_back(w / total);  // weights sum to 1
    }
    return true;
}

bool Simulation::grab(int id, const Eigen::Vector2d& point) {
    // Which tissue is under the finger in the current shape (what the user sees)?
    MaterialPoint m;
    if (!material_point_at(point, m)) return false;
    Grab g;
    g.radius = grab_params_.radius;
    g.rest = point_at(m, rest_);
    rest_and_inside(mesh_, rest_, g.rest, m.triangle, g.inside);
    // Its local deformation, averaged over the triangles around it.
    Eigen::Matrix2d F = Eigen::Matrix2d::Zero();
    double area = 0.0;
    for (int v : mesh_.triangles[m.triangle])
        for (int ei : vertex_elements_[v]) {
            F += elements_[ei].area * deformation_gradient(elements_[ei], x_);
            area += elements_[ei].area;
        }
    if (area > 0.0 && (F / area).determinant() > 0.05) g.F0 = F / area;
    if (!build_patch(g)) return false;
    // The patch centre may differ slightly from the clicked point; keep that
    // offset so the skin doesn't jump when grabbed.
    const Eigen::Vector2d centre = grab_point(g, dofs());
    g.offset = centre - point;
    g.target = centre;
    grabs_[id] = std::move(g);
    wake();
    return true;
}

void Simulation::adopt_grabs(const Simulation& other) {
    // `other.grabs_` is private, but in C++ "private" means private to the
    // class, not to the object: one Simulation may read another one's members.
    for (const auto& [id, old] : other.grabs_) {
        Grab g = old;  // same tissue, same finger; only the nodes are new
        if (build_patch(g)) grabs_[id] = std::move(g);  // else that skin is no longer there
    }
    wake();
}

void Simulation::move_grab(int id, const Eigen::Vector2d& finger) {
    auto it = grabs_.find(id);
    if (it == grabs_.end()) return;
    const Eigen::Vector2d target = finger + it->second.offset;
    if (it->second.target == target) return;
    it->second.target = target;
    wake();
}

std::vector<GrabInfo> Simulation::grab_info() const {
    std::vector<GrabInfo> out;
    for (const auto& [id, g] : grabs_) {
        GrabInfo info;
        info.id = id;
        info.point = grab_point(g, x_);
        info.target = g.target;
        info.force = grab_force(grab_point(g, dofs()) - g.target).norm();
        info.force_limited = info.force >= grab_params_.max_force * (1.0 - 1e-9);
        info.radius = g.radius;
        out.push_back(info);
    }
    return out;
}

// The finger: a spring of stiffness k that saturates at max_force F.
// With gap s = |r| and s0 = F/k (the stretch at which the spring hits F):
//
//   s <= s0:  psi = k s^2 / 2          force = k s      (ordinary spring)
//   s >  s0:  psi = F (s - s0/2)       force = F        (constant pull, slipping)
//
// Both pieces meet with equal value and slope at s0, and psi stays convex.
// This "Huber" shape is common in robust statistics for the same reason: a
// quadratic core with linear tails, smooth enough for Newton.
double Simulation::grab_energy(const Eigen::Vector2d& r) const {
    const double k = grab_params_.stiffness, F = grab_params_.max_force;
    const double s = r.norm(), s0 = F / k;
    return (s <= s0) ? 0.5 * k * s * s : F * (s - 0.5 * s0);
}

Eigen::Vector2d Simulation::grab_force(const Eigen::Vector2d& r) const {
    const double k = grab_params_.stiffness, F = grab_params_.max_force;
    const double s = r.norm();
    return (k * s <= F) ? Eigen::Vector2d(k * r) : Eigen::Vector2d(F * r / s);
}

Eigen::Matrix2d Simulation::grab_stiffness(const Eigen::Vector2d& r) const {
    const double k = grab_params_.stiffness, F = grab_params_.max_force;
    const double s = r.norm();
    if (k * s <= F) return k * Eigen::Matrix2d::Identity();
    // Constant-magnitude pull: no stiffness along the pull direction n, and
    // F/s sideways (the direction of a constant force still turns with r).
    const Eigen::Vector2d n = r / s;
    return (F / s) * (Eigen::Matrix2d::Identity() - n * n.transpose());
}

void Simulation::release_grab(int id) {
    if (grabs_.erase(id) > 0) wake();
}

void Simulation::release_all_grabs() {
    if (!grabs_.empty()) wake();
    grabs_.clear();
}

Eigen::Vector2d Simulation::grab_point(const Grab& g, const Eigen::VectorXd& x) const {
    Eigen::Vector2d p = Eigen::Vector2d::Zero();
    for (size_t a = 0; a < g.nodes.size(); ++a) p += g.weights[a] * x.segment<2>(2 * g.nodes[a]);
    return p;
}

// ---------------------------------------------------------------------------
// Energy, gradient, Hessian
// ---------------------------------------------------------------------------

Eigen::Matrix2d Simulation::deformation_gradient(const Element& e, const Eigen::VectorXd& x) const {
    Eigen::Matrix2d F = Eigen::Matrix2d::Zero();
    for (int a = 0; a < 3; ++a) {
        // (2x1 column) * (1x2 row) = 2x2 "outer product"
        F += x.segment<2>(2 * e.v[a]) * e.grad_n.row(a);
    }
    return F;
}

// ---------------------------------------------------------------------------
// Solver workspace: fast Hessian assembly and reuse of the symbolic factorisation
// ---------------------------------------------------------------------------
// A sparse matrix in Eigen's default "compressed column" (CSC) format is three
// arrays: the values, the row index of each value, and where each column
// starts. Which (row, col) entries exist is the "pattern". For a fixed mesh
// and fixed pins the element part of the Hessian always has the same
// pattern; only the values change between Newton iterations.
//
// Two things therefore only need doing once per pattern:
//  1. Working out where each element's 6x6 block lands in the value array
//     (element_slots). Then assembly is "add 36 numbers at known places",
//     instead of collecting ~80 000 triplets and sorting them every iteration.
//  2. The symbolic part of the sparse LDL^T factorisation: a fill-reducing
//     ordering of the unknowns (AMD, "approximate minimum degree": which
//     order to eliminate them in so the factor stays sparse) and the
//     elimination tree. It depends on the pattern only, so for the same
//     pattern the numbers computed are identical; it was ~10% of solve time.
//
// Lip contact adds entries that come and go (a pair forms, a pair parts), so
// they are kept out of the fixed pattern and added on top; the factorisation re-checks the final pattern and redoes its symbolic
// step only when it actually changed.
struct Simulation::SolverCache::Impl {
    std::vector<char> fixed;          // the pins the pattern was built for
    bool pattern_ready = false;
    SparseMatrix base;                // element + diagonal pattern, values zero
    std::vector<int> element_slots;   // 36 per element: index into the values, -1 = pinned row/col
    std::vector<int> diagonal_slots;  // per dof

    // Per-element results, filled in parallel and then summed in element
    // order on one thread (see parallel.hpp for why that keeps results exact).
    std::vector<double> element_W;
    std::vector<Eigen::Matrix2d> element_P;
    std::vector<Eigen::Matrix<double, 6, 6>> element_K;
    std::unique_ptr<WorkerPool> pool_;  // created on first use
    WorkerPool& pool() {
        if (!pool_) pool_ = std::make_unique<WorkerPool>();
        return *pool_;
    }

    BlockLdlt ldlt;
    // Contacts come and go every iteration; a new matrix pattern each time
    // would mean ordering the matrix anew. Entries once in contact stay in the
    // pattern (as zeros) until there are far more of them than in use.
    std::vector<std::pair<int, int>> contact_slots;  // sorted
    std::map<int, std::array<int, 2>> lip_neighbours;  // before and after along the lip
    int exact_wait = 0;  // iterations to go before the exact stiffness is tried again
};

Simulation::SolverCache::SolverCache() : impl(std::make_unique<Impl>()) {}
Simulation::SolverCache::~SolverCache() = default;
Simulation::SolverCache::SolverCache(const SolverCache&) : impl(std::make_unique<Impl>()) {}
Simulation::SolverCache& Simulation::SolverCache::operator=(const SolverCache&) {
    impl = std::make_unique<Impl>();
    return *this;
}

double Simulation::energy(const Eigen::VectorXd& x) const {
    const double h = params_.thickness;
    double E = 0.0;

    // Energy density of each element, on all cores; then the sum in order.
    SolverCache::Impl& c = cache_.get();
    c.element_W.resize(elements_.size());
    c.pool().run(static_cast<int>(elements_.size()), [&](int begin, int end) {
        for (int k = begin; k < end; ++k)
            c.element_W[k] = element_energy_density(deformation_gradient(elements_[k], x), k);
    });
    for (size_t k = 0; k < elements_.size(); ++k) {
        const double W = c.element_W[k];
        if (W == kInf) return kInf;  // inverted element: this state is not allowed
        E += h * elements_[k].area * W;
    }

    const double k = params_.tether_stiffness;
    if (k > 0.0) {
        for (int i = 0; i < mesh_.vertex_count(); ++i) {
            E += 0.5 * k * tether_weight(i) * (x.segment<2>(2 * i) - rest_.segment<2>(2 * i)).squaredNorm();
        }
    }

    for (const auto& [id, g] : grabs_) {  // C++17 "structured binding" over map entries
        E += grab_energy(grab_point(g, x) - g.target);
    }

    for (const auto& [id, su] : sutures_)
        E += suture_energy(strip_point(su.bite_a, x) - strip_point(su.bite_b, x), su.rest_length, su.pull);

    for (const ContactPair& c : contact_pairs(x)) E += 0.5 * contact_weight(c.node) * c.gap * c.gap;
    return E;
}

Eigen::VectorXd Simulation::gradient(const Eigen::VectorXd& x) const {
    const double h = params_.thickness;
    Eigen::VectorXd g = Eigen::VectorXd::Zero(x.size());

    SolverCache::Impl& c = cache_.get();
    c.element_P.resize(elements_.size());
    c.pool().run(static_cast<int>(elements_.size()), [&](int begin, int end) {
        for (int k = begin; k < end; ++k) c.element_P[k] = element_piola(deformation_gradient(elements_[k], x), k);
    });
    for (size_t k = 0; k < elements_.size(); ++k) {
        const Element& e = elements_[k];
        const Eigen::Matrix2d& P = c.element_P[k];
        // Chain rule: dE/dx_a = h * area * P * grad N_a. This is the internal
        // force the element exerts on node a (with the opposite sign).
        for (int a = 0; a < 3; ++a) {
            g.segment<2>(2 * e.v[a]) += h * e.area * P * e.grad_n.row(a).transpose();
        }
    }

    const double k = params_.tether_stiffness;
    if (k > 0.0) {
        for (int i = 0; i < mesh_.vertex_count(); ++i) {
            g.segment<2>(2 * i) += k * tether_weight(i) * (x.segment<2>(2 * i) - rest_.segment<2>(2 * i));
        }
    }

    for (const auto& [id, gr] : grabs_) {
        // Each patch node carries its weighted share of the finger's force.
        const Eigen::Vector2d f = grab_force(grab_point(gr, x) - gr.target);
        for (size_t a = 0; a < gr.nodes.size(); ++a) g.segment<2>(2 * gr.nodes[a]) += gr.weights[a] * f;
    }

    for (const auto& [id, su] : sutures_) {
        // The thread pulls each bite strip towards the other, the force
        // shared along the strip by its weights (a distributed load).
        std::vector<int> nodes;
        std::vector<double> c;
        suture_terms(su, nodes, c);
        const Eigen::Vector2d f =
            suture_force(strip_point(su.bite_a, x) - strip_point(su.bite_b, x), su.rest_length, su.pull);
        for (size_t i = 0; i < nodes.size(); ++i) g.segment<2>(2 * nodes[i]) += c[i] * f;
    }

    for (const ContactPair& c : contact_pairs(x)) {
        // E = 1/2 w g^2  ->  dE/dq = w g dg/dq. With g < 0 this pushes the
        // node back out of the skin it entered and the lip the other way:
        // equal and opposite (Newton's third law), as the gap only depends on
        // relative positions. (For a vertex pair nodes[2] = nodes[1] and the
        // last entries of dg are 0.)
        int nodes[3];
        contact::Vec6 dg;
        pair_gap(c, x, nodes, &dg, nullptr);
        const contact::Vec6 f = contact_weight(c.node) * c.gap * dg;
        for (int k = 0; k < 3; ++k) g.segment<2>(2 * nodes[k]) += f.segment<2>(2 * k);
    }
    return g;
}

Eigen::Matrix<double, 6, 6> Simulation::element_hessian(const Element& e, const Eigen::VectorXd& x,
                                                      bool project_psd) const {
    // &e - elements_.data(): the element's index, for the wrinkling cache.
    membrane::Mat4 K = element_stiffness(deformation_gradient(e, x), static_cast<int>(&e - elements_.data()));
    if (project_psd) K = membrane::project_psd(K);

    // B maps the element's 6 nodal coordinates to the 4 entries of vec(F):
    // vecF[i + 2j] = sum_a x_a[i] * gradN_a[j]  ->  B(i + 2j, 2a + i) = gradN_a[j].
    Eigen::Matrix<double, 4, 6> B = Eigen::Matrix<double, 4, 6>::Zero();
    for (int a = 0; a < 3; ++a)
        for (int i = 0; i < 2; ++i)
            for (int j = 0; j < 2; ++j) B(i + 2 * j, 2 * a + i) = e.grad_n(a, j);

    return params_.thickness * e.area * B.transpose() * K * B;
}

SparseMatrix Simulation::hessian(const Eigen::VectorXd& x, bool project_psd, bool include_springs) const {
    // Sparse matrices are built from a list of (row, col, value) "triplets";
    // duplicates are summed, which is exactly what assembly needs (several
    // elements contribute to the same node pair).
    std::vector<Eigen::Triplet<double>> trip;
    trip.reserve(elements_.size() * 36 + x.size() + grabs_.size() * 18);

    for (const Element& e : elements_) {
        const Eigen::Matrix<double, 6, 6> Ke = element_hessian(e, x, project_psd);
        for (int r = 0; r < 6; ++r)
            for (int c = 0; c < 6; ++c)
                trip.emplace_back(2 * e.v[r / 2] + r % 2, 2 * e.v[c / 2] + c % 2, Ke(r, c));
    }

    const double k = params_.tether_stiffness;
    if (k > 0.0) {
        for (int i = 0; i < static_cast<int>(x.size()); ++i) trip.emplace_back(i, i, k * tether_weight(i / 2));
    }

    coupling_triplets(x, project_psd, include_springs, trip);

    SparseMatrix H(x.size(), x.size());
    H.setFromTriplets(trip.begin(), trip.end());
    return H;
}

void Simulation::coupling_triplets(const Eigen::VectorXd& x, bool project_psd, bool include_springs,
                                   std::vector<Eigen::Triplet<double>>& trip) const {
    for (const auto& [id, gr] : grabs_) {
        if (!include_springs) break;
        // p = sum w_a x_a, so d2psi/dx_a dx_b = w_a w_b * (2x2 spring stiffness).
        // Note this couples *every pair* of patch nodes: a dense block. step()
        // therefore never assembles it; see with_ties() for what it does instead.
        const Eigen::Matrix2d Kg = grab_stiffness(grab_point(gr, x) - gr.target);
        for (size_t na = 0; na < gr.nodes.size(); ++na)
            for (size_t nb = 0; nb < gr.nodes.size(); ++nb)
                for (int i = 0; i < 2; ++i)
                    for (int j = 0; j < 2; ++j)
                        trip.emplace_back(2 * gr.nodes[na] + i, 2 * gr.nodes[nb] + j,
                                          gr.weights[na] * gr.weights[nb] * Kg(i, j));
    }
    for (const auto& [id, su] : sutures_) {
        if (!include_springs) break;
        // r = sum c_i x_i, so d2E/dx_i dx_j = c_i c_j K (K = 2x2 thread
        // stiffness). Like a grab this couples every pair of nodes of both
        // strips (a hundred and more on a fine mesh), so step() leaves it to
        // with_ties() too.
        std::vector<int> nodes;
        std::vector<double> c;
        suture_terms(su, nodes, c);
        const Eigen::Matrix2d K =
            suture_stiffness(strip_point(su.bite_a, x) - strip_point(su.bite_b, x), su.rest_length, su.pull);
        if (K.isZero()) continue;  // slack thread: no stiffness
        for (size_t i = 0; i < nodes.size(); ++i)
            for (size_t j = 0; j < nodes.size(); ++j)
                for (int d = 0; d < 2; ++d)
                    for (int e = 0; e < 2; ++e)
                        trip.emplace_back(2 * nodes[i] + d, 2 * nodes[j] + e, c[i] * c[j] * K(d, e));
    }

    for (const ContactPair& c : contact_pairs(x)) {
        // d2E/dq2 = w (dg dg^T + g d2g). The first term is a plain spring
        // across the gap (always positive semi-definite). The second comes
        // from the lip rotating under the node, and can be indefinite: the
        // projected (safe) fallback drops it. (Measured: keeping it in the
        // first, exact attempt converges in far fewer iterations than
        // always dropping it, despite the fallback it sometimes triggers.)
        int nodes[3];
        contact::Vec6 dg;
        contact::Mat6 d2g;
        pair_gap(c, x, nodes, &dg, &d2g);
        contact::Mat6 K = dg * dg.transpose();
        // (Pressed into a lip vertex, the two terms together are w I: a plain
        // spring towards the vertex, never indefinite, and needed whole, or
        // the node could slide round the vertex freely. Kept always.)
        if (c.segment < 0 || !project_psd) K += c.gap * d2g;
        K *= contact_weight(c.node);
        for (int r = 0; r < 6; ++r)
            for (int q = 0; q < 6; ++q) trip.emplace_back(2 * nodes[r / 2] + r % 2, 2 * nodes[q / 2] + q % 2, K(r, q));
    }
}

SparseMatrix Simulation::constrained_hessian(const Eigen::VectorXd& x, bool project_psd) const {
    SolverCache::Impl& c = cache_.get();
    const int n = static_cast<int>(x.size());
    if (!c.pattern_ready || c.fixed != fixed_) {
        // Pattern: every (free, free) dof pair that shares an element, plus the
        // whole diagonal (tethers; 1 for pinned dofs). Built from triplets once.
        std::vector<Eigen::Triplet<double>> trip;
        trip.reserve(elements_.size() * 36 + n);
        for (const Element& e : elements_)
            for (int r = 0; r < 6; ++r)
                for (int q = 0; q < 6; ++q) {
                    const int i = 2 * e.v[r / 2] + r % 2, j = 2 * e.v[q / 2] + q % 2;
                    if (!fixed_[i] && !fixed_[j]) trip.emplace_back(i, j, 0.0);
                }
        for (int i = 0; i < n; ++i) trip.emplace_back(i, i, 0.0);
        c.base = SparseMatrix(n, n);
        c.base.setFromTriplets(trip.begin(), trip.end());
        c.base.makeCompressed();

        // Where does entry (i, j) live? Column j's row indices are sorted, so
        // a binary search finds it.
        auto slot = [&c](int i, int j) {
            const auto* rows = c.base.innerIndexPtr();
            const auto* begin = rows + c.base.outerIndexPtr()[j];
            const auto* end = rows + c.base.outerIndexPtr()[j + 1];
            return static_cast<int>(std::lower_bound(begin, end, i) - rows);
        };
        c.element_slots.assign(elements_.size() * 36, -1);
        for (size_t k = 0; k < elements_.size(); ++k) {
            const Element& e = elements_[k];
            for (int r = 0; r < 6; ++r)
                for (int q = 0; q < 6; ++q) {
                    const int i = 2 * e.v[r / 2] + r % 2, j = 2 * e.v[q / 2] + q % 2;
                    if (!fixed_[i] && !fixed_[j]) c.element_slots[36 * k + 6 * q + r] = slot(i, j);
                }
        }
        c.diagonal_slots.resize(n);
        for (int i = 0; i < n; ++i) c.diagonal_slots[i] = slot(i, i);
        c.lip_neighbours.clear();
        for (const LipSegment& s : lip_segments_) {
            c.lip_neighbours.try_emplace(s.u, std::array<int, 2>{s.u, s.u}).first->second[1] = s.v;
            c.lip_neighbours.try_emplace(s.v, std::array<int, 2>{s.v, s.v}).first->second[0] = s.u;
        }
        c.contact_slots.clear();
        c.fixed = fixed_;
        c.pattern_ready = true;
    }

    SparseMatrix A = c.base;  // copies the pattern; values start at zero
    double* value = A.valuePtr();
    c.element_K.resize(elements_.size());
    c.pool().run(static_cast<int>(elements_.size()), [&](int begin, int end) {
        for (int k = begin; k < end; ++k) c.element_K[k] = element_hessian(elements_[k], x, project_psd);
    });
    for (size_t k = 0; k < elements_.size(); ++k) {
        const Eigen::Matrix<double, 6, 6>& Ke = c.element_K[k];
        const int* slots = &c.element_slots[36 * k];
        // Ke.data() is column-major: entry (r, q) at 6 q + r, as the slots are stored.
        for (int t = 0; t < 36; ++t)
            if (slots[t] >= 0) value[slots[t]] += Ke.data()[t];
    }
    const double k = params_.tether_stiffness;
    for (int i = 0; i < n; ++i) {
        if (fixed_[i])
            value[c.diagonal_slots[i]] = 1.0;
        else if (k > 0.0)
            value[c.diagonal_slots[i]] += k * tether_weight(i / 2);
    }

    // Contact on top (its pattern changes; see above).
    std::vector<Eigen::Triplet<double>> trip;
    coupling_triplets(x, project_psd, /*include_springs=*/false, trip);
    trip.erase(std::remove_if(trip.begin(), trip.end(),
                              [this](const Eigen::Triplet<double>& t) { return fixed_[t.row()] || fixed_[t.col()]; }),
               trip.end());
    std::vector<std::pair<int, int>> used;
    for (const auto& t : trip) used.emplace_back(t.col(), t.row());
    std::sort(used.begin(), used.end());
    used.erase(std::unique(used.begin(), used.end()), used.end());
    if (!std::includes(c.contact_slots.begin(), c.contact_slots.end(), used.begin(), used.end())) {
        // Lips slide: make room for contact with the neighbouring nodes too.
        std::set<std::pair<int, int>> nodes;
        for (const auto& [col, row] : used) nodes.emplace(col / 2, row / 2);
        auto around = [&](int v) {
            std::array<int, 3> r{v, v, v};
            const auto it = c.lip_neighbours.find(v);
            if (it != c.lip_neighbours.end()) r = {v, it->second[0], it->second[1]};
            return r;
        };
        for (const auto& [a, b] : std::vector<std::pair<int, int>>(nodes.begin(), nodes.end()))
            for (int p : around(a))
                for (int q : around(b)) nodes.emplace(p, q), nodes.emplace(q, p);
        used.clear();
        for (const auto& [a, b] : nodes)
            for (int i = 0; i < 2; ++i)
                for (int k = 0; k < 2; ++k)
                    if (!fixed_[2 * a + i] && !fixed_[2 * b + k]) used.emplace_back(2 * a + i, 2 * b + k);
        std::sort(used.begin(), used.end());
        std::vector<std::pair<int, int>> all;
        std::set_union(used.begin(), used.end(), c.contact_slots.begin(), c.contact_slots.end(), std::back_inserter(all));
        c.contact_slots = all.size() > 4 * used.size() + 2000 ? used : all;
    }
    for (const auto& [col, row] : c.contact_slots) trip.emplace_back(row, col, 0.0);
    if (!trip.empty()) {
        SparseMatrix extra(n, n);
        extra.setFromTriplets(trip.begin(), trip.end());
        A += extra;
        A.makeCompressed();
    }
    return A;
}

double Simulation::max_node_force(const Eigen::VectorXd& g) const {
    double m = 0.0;
    for (int i = 0; i < mesh_.vertex_count(); ++i) m = std::max(m, g.segment<2>(2 * i).norm());
    return m;
}

double Simulation::residual_tolerance() const {
    // Typical force in the problem: membrane tension (mu * h) times an element
    // length, plus a tether spring over one element. "Converged" means the
    // largest leftover force is a tiny fraction of that.
    const double L = mean_edge_;
    const double scale = (params_.shear_modulus + params_.fibre_stiffness) * params_.thickness * L +
                         params_.tether_stiffness * L * L * L;
    return rest_tolerance_ * scale;
}

double Simulation::min_area_ratio() const {
    double m = kInf;
    for (const Element& e : elements_) m = std::min(m, deformation_gradient(e, x_).determinant());
    return m;
}

double Simulation::max_area_ratio() const {
    double m = -kInf;
    for (const Element& e : elements_) m = std::max(m, deformation_gradient(e, x_).determinant());
    return m;
}

namespace {

// Principal stresses of a symmetric 2x2 tensor: mean +/- the radius of
// Mohr's circle; the direction of the largest from the angle 2 theta.
PrincipalStress principal(const Eigen::Matrix2d& sigma) {
    PrincipalStress p;
    const double mean = 0.5 * (sigma(0, 0) + sigma(1, 1));
    const double half_diff = 0.5 * (sigma(0, 0) - sigma(1, 1));
    const double shear = 0.5 * (sigma(0, 1) + sigma(1, 0));
    const double radius = std::sqrt(half_diff * half_diff + shear * shear);
    p.s1 = mean + radius;
    p.s2 = mean - radius;
    const double theta = 0.5 * std::atan2(shear, half_diff);
    p.dir1 = Eigen::Vector2d(std::cos(theta), std::sin(theta));
    return p;
}

}  // namespace

Eigen::Matrix2d Simulation::resting_stress() const {
    // At rest F = I, so sigma = P(I) I^T.
    return element_piola(Eigen::Matrix2d::Identity());
}

std::vector<PrincipalStress> Simulation::triangle_principal(bool relative) const {
    std::vector<PrincipalStress> out(mesh_.triangle_count());
    const Eigen::Matrix2d rest = relative ? resting_stress() : Eigen::Matrix2d::Zero();
    for (const Element& e : elements_) {
        // Cauchy ("true") stress: force per area of the *deformed* skin.
        // In general sigma = P F^T / det(F_3D); skin is incompressible, so the
        // 3D volume ratio det(F_3D) is 1 and sigma = P F^T. With prestretch,
        // P F^T = P_e G^T F^T = P_e F_e^T. Plane stress means the third
        // (through-thickness) principal stress is 0.
        // A shape shown between two solved ones may fold a triangle, which has
        // no stress to speak of: use the solver's there.
        Eigen::Matrix2d F = deformation_gradient(e, x_);
        if (!(F.determinant() > 0.0)) F = deformation_gradient(e, dofs());
        out[e.triangle] = principal(element_piola(F) * F.transpose() - rest);
    }
    return out;
}

Eigen::VectorXd Simulation::triangle_field(Field field, bool relative) const {
    Eigen::VectorXd out = Eigen::VectorXd::Zero(mesh_.triangle_count());
    if (field != Field::AreaChange && field != Field::ExcessSkin) {
        const std::vector<PrincipalStress> p = triangle_principal(relative);
        for (const Element& e : elements_) {
            const double s1 = p[e.triangle].s1, s2 = p[e.triangle].s2;
            out[e.triangle] = field == Field::MaxPrincipalStress   ? s1
                              : field == Field::MinPrincipalStress ? s2
                                                                   : std::sqrt(s1 * s1 - s1 * s2 + s2 * s2);
        }
        return out;
    }
    for (const Element& e : elements_) {
        const Eigen::Matrix2d F = deformation_gradient(e, x_);
        if (field == Field::AreaChange)
            out[e.triangle] = F.determinant();  // relative to the rest (in vivo) area
        else  // ExcessSkin, measured from the natural (unstretched) skin: F_e = F G.
            out[e.triangle] = membrane::excess_length(membrane::relax(F * prestretch_, material_));
    }
    return out;
}

Eigen::VectorXd Simulation::vertex_field(Field field, bool relative) const {
    const Eigen::VectorXd per_triangle = triangle_field(field, relative);
    Eigen::VectorXd sum = Eigen::VectorXd::Zero(mesh_.vertex_count());
    Eigen::VectorXd weight = Eigen::VectorXd::Zero(mesh_.vertex_count());
    for (const Element& e : elements_)
        for (int v : e.v) {
            sum[v] += e.area * per_triangle[e.triangle];
            weight[v] += e.area;
        }
    for (int v = 0; v < sum.size(); ++v)
        if (weight[v] > 0.0) sum[v] /= weight[v];
    return sum;
}

// ---------------------------------------------------------------------------
// Sutures
// ---------------------------------------------------------------------------

bool Simulation::valid(const MaterialPoint& p) const {
    return p.triangle >= 0 && p.triangle < mesh_.triangle_count() && p.weights.allFinite();
}

Eigen::Vector2d Simulation::point_at(const MaterialPoint& p, const Eigen::VectorXd& x) const {
    const Triangle& t = mesh_.triangles[p.triangle];
    return p.weights[0] * x.segment<2>(2 * t[0]) + p.weights[1] * x.segment<2>(2 * t[1]) +
           p.weights[2] * x.segment<2>(2 * t[2]);
}

Eigen::Vector2d Simulation::position_of(const MaterialPoint& p) const {
    return valid(p) ? point_at(p, x_) : Eigen::Vector2d::Zero();
}

void Simulation::suture_terms(const Suture& su, std::vector<int>& nodes, std::vector<double>& c) const {
    nodes = su.bite_a.nodes;
    c = su.bite_a.weights;
    for (size_t i = 0; i < su.bite_b.nodes.size(); ++i) {
        nodes.push_back(su.bite_b.nodes[i]);
        c.push_back(-su.bite_b.weights[i]);
    }
}

Eigen::Vector2d Simulation::strip_point(const Bite& b, const Eigen::VectorXd& x) const {
    Eigen::Vector2d p = Eigen::Vector2d::Zero();
    for (size_t i = 0; i < b.nodes.size(); ++i) p += b.weights[i] * x.segment<2>(2 * b.nodes[i]);
    return p;
}

double Simulation::nearest_cut_point(const Eigen::Vector2d& X, Eigen::Vector2d& W) const {
    W = X;
    double best = kInf;
    for (const Edge& e : mesh_.cut_edges) {
        const Eigen::Vector2d A = rest_.segment<2>(2 * e[0]), B = rest_.segment<2>(2 * e[1]);
        double t = 0.0;
        const double d = point_segment_distance(X, A, B, &t);
        if (d < best) {
            best = d;
            W = A + t * (B - A);
        }
    }
    return best == kInf ? 0.0 : best;
}

// The bite of one side: the strip of tissue from the needle hole X to the
// nearest wound edge point W (at rest), strip_width wide, with rounded ends.
// The thread's pull is spread over that area as a distributed load q, with
// a bell-shaped profile across the strip (full on the centre line, fading to
// zero at the sides). In finite elements a distributed load reaches the nodes
// as the "consistent load vector"  f_i = integral of N_i q dA,  N_i being the
// node's shape function. It is computed here by sampling the strip densely
// (much finer than the elements): each sample finds its triangle and shares
// its weight among the three corners by its barycentric coordinates, which
// are exactly the N_i. Unlike picking "nodes inside the strip", this works at
// any mesh size and converges as the mesh is refined.
//
// Samples must stay on the needle's side of the incision (near W the strip
// touches the cut, where both lips share rest positions). So only triangles
// reachable from the needle hole within the strip, without crossing the cut,
// may receive load.
Simulation::Bite Simulation::build_bite(const MaterialPoint& entry) const {
    Bite bite;
    const Eigen::Vector2d X = point_at(entry, rest_);
    Eigen::Vector2d W;
    bite.depth = nearest_cut_point(X, W);
    const double hw = 0.5 * suture_params_.strip_width;

    // 1. Triangles reachable from the needle hole without crossing an incision.
    const std::vector<char> near = triangles_near(entry.triangle, Eigen::Matrix2d::Identity(), Eigen::Vector2d::Zero(),
                                                  X, W, hw);
    const Triangle& start = mesh_.triangles[entry.triangle];

    // 2. Sample the strip on a fine grid aligned with it.
    const Eigen::Vector2d axis = (bite.depth > 1e-9) ? Eigen::Vector2d((W - X) / bite.depth) : Eigen::Vector2d(1, 0);
    const Eigen::Vector2d side(-axis.y(), axis.x());
    const double ds = hw / 6.0;
    std::map<int, double> load;  // node -> weight
    const int nu = static_cast<int>(std::ceil((bite.depth + 2.0 * hw) / ds));
    const int nv = static_cast<int>(std::ceil(2.0 * hw / ds));
    for (int iu = 0; iu < nu; ++iu) {
        for (int iv = 0; iv < nv; ++iv) {
            // Cell centres, from hw behind the needle hole to hw past W.
            const double u = -hw + (iu + 0.5) * ds, v = -hw + (iv + 0.5) * ds;
            const Eigen::Vector2d p = X + u * axis + v * side;
            const double d = point_segment_distance(p, X, W) / hw;
            if (d >= 1.0) continue;
            const double q = (1.0 - d * d) * (1.0 - d * d);  // load profile
            Eigen::Vector3d w;
            const int t = rest_locator_.locate(p, &w, 1e-9);
            if (t < 0) continue;  // off the sheet, or in the gap of an incision
            const Triangle& tri = mesh_.triangles[t];
            if (!near[t]) continue;  // other lip
            for (int k = 0; k < 3; ++k) load[tri[k]] += q * w[k];
        }
    }

    double total = 0.0;
    for (const auto& [node, w] : load)
        if (w > 0.0) {
            bite.nodes.push_back(node);
            bite.weights.push_back(w);
            total += w;
        }
    if (bite.nodes.empty() || !(total > 0.0)) {
        // Nothing sampled (a strip narrower than rounding, say): fall back to
        // the needle hole itself.
        bite.nodes.assign(start.begin(), start.end());
        bite.weights = {entry.weights[0], entry.weights[1], entry.weights[2]};
        total = 1.0;
    }
    for (double& w : bite.weights) w /= total;
    bite.centre_offset = (strip_point(bite, rest_) - W).norm();
    // The wound edge this bite reaches, on the needle's own lip: both lips
    // share W at rest, so look a hair from W towards the needle hole.
    if (bite.depth > 1e-9 && !locate_rest(W, W + 1e-3 * (X - W), bite.edge)) bite.edge.triangle = -1;
    return bite;
}

void Simulation::rebuild_suture(Suture& s) const {
    s.bite_a = build_bite(s.a);
    s.bite_b = build_bite(s.b);
    // With the wound edges touching, the two strip centres sit their offsets
    // apart (straight across the wound). Tying tighter shortens the loop.
    s.rest_length = std::max(
        0.0, s.bite_a.centre_offset + s.bite_b.centre_offset - s.tightness * (s.bite_a.depth + s.bite_b.depth));
}

// The thread, as a function of the gap r between its two ends, tied to
// length L. With s = |r|:
//   s <= L:  slack, E = 0
//   s >  L:  E = k/2 (s - L)^2, pulling with force k (s - L) along r.
// Its Hessian splits into the direction along the thread (stiffness k) and
// across it (k (1 - L/s)): a taut string resists being stretched more than
// being swung sideways. For L = 0 both are k: the plain spring k I.
// E is continuous with a continuous slope at s = L, and convex, so Newton and
// the line search handle the switch between slack and taut.
//
// Pulling a stitch tight. While the hand pulls the thread with tension
// P, the thread slides through the knot: the loop closes with force 2P (it
// crosses the wound twice), whatever its tied length, as long as the knot
// slides. It stops sliding where the spring k (s - L) alone would pull harder
// than that (the knot does not slip back: the loop cannot get longer). So the
// force is max(2P, k (s - L)), from
//   E = 2P s + k/2 max(0, s - L')^2,   L' = L + 2P/k.
// The first term is a constant force (energy rising linearly with distance);
// the second takes over smoothly where the stretched spring reaches 2P. Both
// are convex, and E has a continuous slope, like the forceps' Huber spring.
// In the first term s is replaced by sqrt(s^2 + eps^2), which only differs
// for s < ~eps: it keeps the across-the-thread stiffness 2P/s finite.
// While the hand holds the thread, L stays what it was when the grab began:
// the tension follows the hand both ways (pull harder, the edges close; ease
// off, they open again), but never drops below what the knot already holds.
// Letting go (release_suture_pull) is when the knot takes up what the pull
// gained: L becomes as short as the pull has drawn it (ratchet()).
namespace {
constexpr double kPullEps = 0.01;  // mm
}

double Simulation::suture_energy(const Eigen::Vector2d& r, double L, double P) const {
    const double k = suture_params_.stiffness;
    double E = 0.0;
    if (P > 0.0) {
        E += 2.0 * P * std::sqrt(r.squaredNorm() + kPullEps * kPullEps);
        L += 2.0 * P / k;
    }
    const double stretch = r.norm() - L;
    return stretch > 0.0 ? E + 0.5 * k * stretch * stretch : E;
}

Eigen::Vector2d Simulation::suture_force(const Eigen::Vector2d& r, double L, double P) const {
    const double k = suture_params_.stiffness;
    Eigen::Vector2d f = Eigen::Vector2d::Zero();
    if (P > 0.0) {
        f += 2.0 * P * r / std::sqrt(r.squaredNorm() + kPullEps * kPullEps);
        L += 2.0 * P / k;
    }
    if (L <= 0.0) return f + k * r;
    const double s = r.norm();
    return s > L ? Eigen::Vector2d(f + k * (s - L) * r / s) : f;
}

Eigen::Matrix2d Simulation::suture_stiffness(const Eigen::Vector2d& r, double L, double P) const {
    const double k = suture_params_.stiffness;
    Eigen::Matrix2d K = Eigen::Matrix2d::Zero();
    if (P > 0.0) {
        // d2/dr2 of 2P sqrt(|r|^2 + eps^2): 2P (I / q - r r^T / q^3).
        const double q = std::sqrt(r.squaredNorm() + kPullEps * kPullEps);
        K += 2.0 * P * (Eigen::Matrix2d::Identity() / q - r * r.transpose() / (q * q * q));
        L += 2.0 * P / k;
    }
    if (L <= 0.0) return K + k * Eigen::Matrix2d::Identity();
    const double s = r.norm();
    if (!(s > L)) return K;
    const Eigen::Vector2d n = r / s;
    const Eigen::Matrix2d along = n * n.transpose();
    return K + k * (along + (1.0 - L / s) * (Eigen::Matrix2d::Identity() - along));
}

// The tied length L is stored as the tightness that gives it (see
// rebuild_suture), so it survives re-meshing like any other suture.
void Simulation::set_loop_length(Suture& su, double L) const {
    const double bites = su.bite_a.depth + su.bite_b.depth;
    su.tightness = (su.bite_a.centre_offset + su.bite_b.centre_offset - L) / std::max(bites, 1e-9);
    su.rest_length = std::max(0.0, L);
}

// On letting go, the knot holds the loop as short as the pull drew it: the
// distance s it spans less the stretch 2P/k the pull holds it at. Since it
// never slides back, L only ever decreases.
void Simulation::ratchet(Suture& su) {
    if (!(su.pull > 0.0)) return;
    const double s = (strip_point(su.bite_a, dofs()) - strip_point(su.bite_b, dofs())).norm();
    const double L = std::max(0.0, s - 2.0 * su.pull / suture_params_.stiffness);
    if (L < su.rest_length) {
        su.slid += su.rest_length - L;
        set_loop_length(su, L);
    }
}

int Simulation::add_suture(const MaterialPoint& a, const MaterialPoint& b, double tightness, int thread) {
    if (!valid(a) || !valid(b) || !std::isfinite(tightness)) return -1;
    Suture s;
    s.a = a;
    s.b = b;
    s.tightness = tightness;
    s.thread = thread_strength(thread) > 0.0 ? thread : 0;
    rebuild_suture(s);
    const int id = next_suture_id_++;
    sutures_[id] = std::move(s);
    wake();
    lift_if_far(sutures_.at(id));
    return id;
}

int Simulation::add_loose_suture(const MaterialPoint& a, const MaterialPoint& b, int thread) {
    const int id = add_suture(a, b, 0.0, thread);
    if (id >= 0) make_suture_loose(id);
    return id;
}

bool Simulation::make_suture_loose(int id) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    Suture& su = it->second;
    su.locked = false;  // the first throw only
    su.pull = 0.0;
    su.slid = 0.0;
    const double s = (strip_point(su.bite_a, dofs()) - strip_point(su.bite_b, dofs())).norm();
    set_loop_length(su, s + suture_params_.loose_slack * (su.bite_a.depth + su.bite_b.depth));
    wake();
    return true;
}

bool Simulation::set_suture_pull(int id, double tension) {
    auto it = sutures_.find(id);
    if (it == sutures_.end() || !std::isfinite(tension)) return false;
    Suture& su = it->second;
    tension = std::clamp(tension, 0.0, 1e3);
    su.pull = tension;  // L is left alone until the hand lets go
    wake();
    // The hand's pull is the thread's tension, known exactly: a thread
    // pulled harder than it can hold snaps there and then.
    const double strength = thread_strength(su.thread);
    if (suture_params_.can_break && strength > 0.0 && tension > strength) snap_suture(id);
    return true;
}

bool Simulation::set_suture_drawn(int id, double mm) {
    auto it = sutures_.find(id);
    if (it == sutures_.end() || !std::isfinite(mm)) return false;
    Suture& su = it->second;
    if (su.grab_L < 0.0) {  // taking hold: what the knot holds now is the floor
        su.grab_L = su.rest_length;
        su.grab_slid = su.slid;
    }
    const double L = std::max(0.0, su.grab_L - std::clamp(mm, 0.0, 1e4));
    su.slid = su.grab_slid + (su.grab_L - L);
    set_loop_length(su, L);
    wake();
    return true;
}

bool Simulation::release_suture_pull(int id) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    ratchet(it->second);
    it->second.grab_L = -1.0;
    it->second.pull = 0.0;
    wake();
    return true;
}

bool Simulation::lock_suture(int id) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    release_suture_pull(id);
    it->second.locked = true;
    return true;
}

bool Simulation::unlock_suture(int id) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    it->second.locked = false;
    return true;
}

bool Simulation::set_suture_tightness(int id, double tightness) {
    auto it = sutures_.find(id);
    if (it == sutures_.end() || !std::isfinite(tightness)) return false;
    it->second.tightness = tightness;
    rebuild_suture(it->second);
    wake();
    return true;
}

bool Simulation::set_suture_thread(int id, int thread) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    it->second.thread = thread_strength(thread) > 0.0 ? thread : 0;
    wake();  // a weaker thread may now be overloaded
    return true;
}

bool Simulation::suture_strip(int id, int side, std::vector<int>& nodes, std::vector<double>& weights) const {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    const Bite& b = side == 0 ? it->second.bite_a : it->second.bite_b;
    nodes = b.nodes;
    weights = b.weights;
    return true;
}

bool Simulation::material_point_at(const Eigen::Vector2d& point, MaterialPoint& out) const {
    for (const Element& e : elements_) {
        const Eigen::Vector2d a = x_.segment<2>(2 * e.v[0]);
        const Eigen::Vector2d b = x_.segment<2>(2 * e.v[1]);
        const Eigen::Vector2d c = x_.segment<2>(2 * e.v[2]);
        if (!(signed_area(a, b, c) > 0.0)) continue;
        const Eigen::Vector3d w = barycentric(a, b, c, point);
        if (w.minCoeff() >= -1e-9) {
            out.triangle = e.triangle;
            out.weights = w;
            return true;
        }
    }
    return false;
}

double Simulation::bite(const MaterialPoint& p) const {
    if (!valid(p)) return 0.0;
    Eigen::Vector2d W;
    return nearest_cut_point(point_at(p, rest_), W);
}

void Simulation::snap_suture(int id) {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return;
    const Suture& su = it->second;
    SutureBreak brk;
    brk.id = id;
    brk.a = point_at(su.a, x_);
    brk.b = point_at(su.b, x_);
    brk.tension = std::max(su.pull, 0.5 * suture_force(strip_point(su.bite_a, x_) - strip_point(su.bite_b, x_),
                                                       su.rest_length, su.pull).norm());
    brk.thread = su.thread;
    sutures_.erase(it);
    suture_breaks_.push_back(brk);
    wake();
}

bool Simulation::remove_suture(int id) {
    if (sutures_.erase(id) == 0) return false;
    wake();
    return true;
}

void Simulation::clear_sutures() {
    if (!sutures_.empty()) wake();
    sutures_.clear();
}

std::vector<SutureInfo> Simulation::suture_info() const {
    std::vector<SutureInfo> out;
    for (const auto& [id, su] : sutures_) {
        SutureInfo info;
        info.id = id;
        info.a = point_at(su.a, x_);
        info.b = point_at(su.b, x_);
        // Where it is drawn: as shown. What it carries: from the solver's state.
        const double shown = (strip_point(su.bite_a, x_) - strip_point(su.bite_b, x_)).norm();
        const Eigen::Vector2d ca = strip_point(su.bite_a, dofs()), cb = strip_point(su.bite_b, dofs());
        info.force = suture_force(ca - cb, su.rest_length, su.pull).norm();
        info.tightness = su.tightness;
        info.rest_length = su.rest_length;
        info.bites = su.bite_a.depth + su.bite_b.depth;
        info.thread = su.thread;
        info.tension = 0.5 * info.force;  // the loop crosses the wound twice
        info.strength = thread_strength(su.thread);
        info.load = info.strength > 0.0 ? info.tension / info.strength : 0.0;
        info.locked = su.locked;
        info.pull = su.pull;
        // A thread the hand is pulling is taut, whatever length the knot
        // has taken up so far (it is drawn through as the hand pulls).
        info.slack = su.pull > 0.0 ? 0.0 : std::max(0.0, su.rest_length - shown);
        info.slid = su.slid;
        if (valid(su.bite_a.edge) && valid(su.bite_b.edge))
            info.lip_gap = (point_at(su.bite_a.edge, dofs()) - point_at(su.bite_b.edge, dofs())).norm();

        // Loop stress: the Cauchy stress component along the thread,
        // n^T sigma n, averaged over the elements of both bite strips with the
        // strips' own weights (each node shares its weight among its elements).
        // An average rather than a peak: it does not depend on the mesh.
        Eigen::Vector2d dir = cb - ca;
        if (dir.norm() < 1e-9) dir = info.b - info.a;
        const Eigen::Vector2d nrm = dir.norm() > 1e-12 ? Eigen::Vector2d(dir.normalized()) : Eigen::Vector2d(1, 0);
        std::map<int, double> element_weight;
        for (const Bite* b : {&su.bite_a, &su.bite_b})
            for (size_t i = 0; i < b->nodes.size(); ++i) {
                const auto& els = vertex_elements_[b->nodes[i]];
                for (int ei : els) element_weight[ei] += b->weights[i] / static_cast<double>(els.size());
            }
        double sum = 0.0, wsum = 0.0;
        for (const auto& [ei, w] : element_weight) {
            const Eigen::Matrix2d F = deformation_gradient(elements_[ei], dofs());
            const Eigen::Matrix2d sigma = element_piola(F) * F.transpose();
            sum += w * nrm.dot(sigma * nrm);
            wsum += w;
        }
        info.loop_stress = wsum > 0.0 ? sum / wsum : 0.0;
        out.push_back(info);
    }
    return out;
}

bool Simulation::nearest_lip_point(const Eigen::Vector2d& point, double max_distance, MaterialPoint& out) const {
    double best = max_distance;
    bool found = false;
    for (const auto& [edge, tri] : lip_triangle_) {
        double t = 0.0;
        const double d = point_segment_distance(point, x_.segment<2>(2 * edge[0]), x_.segment<2>(2 * edge[1]), &t);
        if (d < best) {
            best = d;
            found = true;
            // Weights: (1 - t) on edge[0], t on edge[1], 0 on the third corner.
            out.triangle = tri;
            for (int k = 0; k < 3; ++k) {
                const int v = mesh_.triangles[tri][k];
                out.weights[k] = (v == edge[0]) ? 1.0 - t : (v == edge[1]) ? t : 0.0;
            }
        }
    }
    return found;
}

bool Simulation::opposite_lip_point(const MaterialPoint& p, MaterialPoint& out) const {
    if (!valid(p)) return false;
    const Eigen::Vector2d X = point_at(p, rest_);
    const Eigen::Vector2d here = point_at(p, x_);
    // The nodes p actually depends on (non-zero weight).
    const Triangle& tp = mesh_.triangles[p.triangle];
    auto uses = [&](int v) {
        for (int k = 0; k < 3; ++k)
            if (tp[k] == v && std::abs(p.weights[k]) > 1e-12) return true;
        return false;
    };
    // Candidates: lip edges through the same rest point X, built from
    // *different* nodes. A neighbouring edge of the same lip shares p's node;
    // at a cut's tip both lips share the single tip node: neither qualifies.
    // Where several cuts meet there can be more than one candidate: take the
    // one farthest away right now (the gap a suture would have to close).
    double best = -1.0;
    for (const auto& [edge, tri] : lip_triangle_) {
        const Eigen::Vector2d A = rest_.segment<2>(2 * edge[0]), B = rest_.segment<2>(2 * edge[1]);
        if (!((B - A).squaredNorm() > 0.0)) continue;
        double t = 0.0;
        if (point_segment_distance(X, A, B, &t) > 1e-7 * mean_edge_) continue;  // not through X
        if ((t < 1.0 - 1e-12 && uses(edge[0])) || (t > 1e-12 && uses(edge[1]))) continue;
        MaterialPoint q;
        q.triangle = tri;
        for (int k = 0; k < 3; ++k) {
            const int v = mesh_.triangles[tri][k];
            q.weights[k] = (v == edge[0]) ? 1.0 - t : (v == edge[1]) ? t : 0.0;
        }
        const double d = (point_at(q, x_) - here).norm();
        if (d > best) {
            best = d;
            out = q;
        }
    }
    return best >= 0.0;
}

bool Simulation::suture_record(int id, SutureRecord& out) const {
    auto it = sutures_.find(id);
    if (it == sutures_.end()) return false;
    const Suture& su = it->second;
    out.id = id;
    out.tightness = su.tightness;
    out.thread = su.thread;
    out.locked = su.locked;
    out.slid = su.slid;
    out.rest_a = point_at(su.a, rest_);
    out.rest_b = point_at(su.b, rest_);
    rest_and_inside(mesh_, rest_, out.rest_a, su.a.triangle, out.inside_a);
    rest_and_inside(mesh_, rest_, out.rest_b, su.b.triangle, out.inside_b);
    return true;
}

bool Simulation::locate_rest(const Eigen::Vector2d& X, const Eigen::Vector2d& inside, MaterialPoint& out) const {
    int tri = rest_locator_.locate(inside, nullptr, 1e-6);
    if (tri < 0) tri = rest_locator_.locate(X, nullptr, 1e-3);
    if (tri < 0) return false;
    const Triangle& t = mesh_.triangles[tri];
    out.triangle = tri;
    out.weights = barycentric(mesh_.rest_positions.col(t[0]), mesh_.rest_positions.col(t[1]),
                              mesh_.rest_positions.col(t[2]), X);
    return true;
}

int Simulation::restore_suture(const SutureRecord& r) {
    Suture s;
    s.tightness = r.tightness;
    s.thread = thread_strength(r.thread) > 0.0 ? r.thread : 0;
    s.locked = r.locked;
    s.slid = r.slid;
    if (!locate_rest(r.rest_a, r.inside_a, s.a) || !locate_rest(r.rest_b, r.inside_b, s.b)) return -1;
    rebuild_suture(s);  // this mesh: new bite strips, same tissue
    const int id = (r.id > 0 && sutures_.count(r.id) == 0) ? r.id : next_suture_id_;
    sutures_[id] = std::move(s);
    next_suture_id_ = std::max(next_suture_id_, id + 1);
    wake();
    lift_if_far(sutures_.at(id));
    return id;
}

// Re-create the sutures of a simulation of the same skin on another mesh:
// a snapshot of each in the old mesh, tied again in this one.
void Simulation::adopt_sutures(const Simulation& other) {
    for (const auto& [id, su] : other.sutures_) {
        SutureRecord r;
        if (!other.suture_record(id, r) || restore_suture(r) != id) continue;
        // A thread in the hand stays in the hand.
        Suture& s = sutures_.at(id);
        s.pull = su.pull;
        s.grab_L = su.grab_L;
        s.grab_slid = su.grab_slid;
    }
    next_suture_id_ = std::max(next_suture_id_, other.next_suture_id_);
    wake();
    // Lifted skin stays lifted, a tangle being freed stays so.
    lips_ = other.lips_;
    sorting_lips_ = other.sorting_lips_;
    pairs_valid_ = false;
    free_attempts_ = other.free_attempts_;
    free_iterations_ = other.free_iterations_;
    free_pressure_ = other.free_pressure_;
    free_overlap_ = other.free_overlap_;
}

std::vector<SutureBreak> Simulation::take_suture_breaks() {
    std::vector<SutureBreak> out;
    out.swap(suture_breaks_);
    return out;
}

// Called by step() once the sheet is in equilibrium. Only then are the
// suture forces meaningful: while Newton is still on its way (say, just after
// a suture is tied across a wide gap), the thread is momentarily stretched
// far more than it will be once the skin has followed.
//
// Only the single most overloaded suture snaps; the solver then finds the new
// equilibrium, in which its neighbours carry its share of the load, and the
// next check decides whether one of them snaps too. A closure that is too
// tight therefore fails one suture at a time, worst first, as it does in
// real life ("unzipping").
bool Simulation::snap_overloaded_suture() {
    if (!suture_params_.can_break) return false;
    int worst = -1;
    double worst_load = 1.0;
    for (const SutureInfo& info : suture_info()) {
        if (info.strength > 0.0 && info.load > worst_load) {
            worst_load = info.load;
            worst = info.id;
        }
    }
    if (worst < 0) return false;
    snap_suture(worst);
    return true;
}

// ---------------------------------------------------------------------------
// Contact between incision lips
// ---------------------------------------------------------------------------
//
// Without contact the two lips of a wound can pass through each other: a knot
// tied tight makes them overlap instead of pressing together. Here, a lip
// node that has entered skin other than its own is pushed back out by a
// penalty spring:
//
//   E = 1/2 w g^2,   w = k_c h l / 2,   g = -(depth of the node inside).
//
// k_c is the contact stiffness (pressure per mm of overlap), h the skin
// thickness and l the node's share of lip length, so the force is the contact
// pressure k_c |g| times the area h l it acts on: refining the mesh does not
// change the result. The 1/2: every lip node is checked, on both lips, so
// each side carries half of the pressure between them ("two-half-pass").
// Neither side is privileged, and a sharp corner of one lip that pokes into
// the other is caught as that corner's own node.
//
// The depth is the distance to the nearest point of a lip (a point inside a
// lip edge, or a lip vertex), i.e. the signed distance to the edge of the
// skin it entered. Two properties make this robust:
//  - It is continuous. A node can only get into or out of other skin by
//    crossing a lip, where the depth is 0, so the energy never jumps.
//    (Simpler rules, such as "behind which lip segment?", fail near corners
//    and where incisions cross: the energy jumps, and Newton's line search
//    stalls. That is how this design was arrived at.)
//  - It handles corners exactly: inside the corner of a flap the nearest
//    edge is the one actually pressed into.
// "Inside skin other than its own" is tested literally: is the node inside
// a triangle that it is not a corner of (TriangleLocator on the current
// shape)?
//
// Why a penalty, not a barrier: barrier methods (e.g. IPC, incremental
// potential contact) keep surfaces strictly apart with an energy that is
// infinite at zero gap. But right after a cut, both lips lie exactly on top of
// each other (gap 0): with a barrier, the freshly cut skin would start in an
// impossible state. A penalty is zero for touching lips and only acts on
// overlap, so a fresh cut, a gaping wound and a closed one all work the same
// way. The cost: a tiny overlap remains (pressure / k_c).
//
// Everything is found from the current positions every time, so a lip can
// slide any distance along another (a flap being inset). Contact keeps no
// history, which also means it carries over re-meshing for free. It is
// frictionless.

double Simulation::contact_weight(int node) const {
    return contact_params_.stiffness * params_.thickness * 0.5 * lip_length_[node];
}

// energy(), gradient() and hessian() are usually called at the same
// positions in turn (and the line search's tunnelling check once more), so
// the pairs of the last positions asked about are kept.
const std::vector<Simulation::ContactPair>& Simulation::contact_pairs(const Eigen::VectorXd& x) const {
    if (!(pairs_valid_ && pairs_x_.size() == x.size() && pairs_x_ == x)) {
        pairs_ = find_contact_pairs(x);
        pairs_x_ = x;
        pairs_valid_ = true;
    }
    return pairs_;
}

std::vector<Simulation::ContactPair> Simulation::find_contact_pairs(const Eigen::VectorXd& x) const {
    std::vector<ContactPair> pairs;
    if (!contact_params_.enabled || lips_ != Lips::Contact || lip_segments_.empty()) return pairs;

    // 1. Which lip nodes lie inside skin that is not their own? A grid of
    //    the triangles in their current shape answers "which triangle is
    //    this point in?" quickly (TriangleLocator, as used for cutting).
    //    A lip node always sits on a corner of its own triangles: those are
    //    skipped. On the edge of another triangle counts as inside (on a lip
    //    edge the depth below is 0 anyway, so that costs nothing).
    const Eigen::Map<const Eigen::Matrix2Xd> pos(x.data(), 2, mesh_.vertex_count());
    const TriangleLocator locator(pos, mesh_.triangles);

    const size_t ns = lip_segments_.size();
    for (int node : lip_nodes_) {
        const Eigen::Vector2d p = pos.col(node);
        Eigen::Vector3d w;
        if (locator.locate(p, &w, 1e-12, node) < 0) continue;  // not inside other skin

        // 2. How deep: the distance to the nearest lip (not its own edges),
        //    i.e. to the edge of the skin it has entered. The nearest point
        //    is either inside a lip segment or one of the lip's vertices.
        ContactPair best{node, -1, -1, 0.0};
        double best_d = kInf;
        for (size_t k = 0; k < ns; ++k) {
            const LipSegment& sg = lip_segments_[k];
            if (sg.u == node || sg.v == node) continue;
            const Eigen::Vector2d u = pos.col(sg.u), v = pos.col(sg.v);
            // Cheap reject: farther from the segment's bounding box than the best so far.
            const Eigen::Vector2d lo = u.cwiseMin(v), hi = u.cwiseMax(v);
            const Eigen::Vector2d out = (lo - p).cwiseMax(p - hi).cwiseMax(0.0);
            if (out.norm() >= best_d) continue;
            const double s = (v - u).squaredNorm() > 1e-24 ? contact::projection(p, u, v) : 0.0;
            if (s > 0.0 && s < 1.0) {
                const double d = std::abs(contact::signed_gap(p, u, v));
                if (d < best_d) {
                    best_d = d;
                    best.segment = static_cast<int>(k);
                    best.vertex = -1;
                }
            } else {
                const int c = s <= 0.0 ? sg.u : sg.v;
                const double d = (p - pos.col(c)).norm();
                if (d < best_d) {
                    best_d = d;
                    best.segment = -1;
                    best.vertex = c;
                }
            }
        }
        if (!(best_d > 0.0) || best_d == kInf) continue;
        best.gap = -best_d;
        pairs.push_back(best);
    }
    return pairs;
}

// The gap of one contact pair, g = -(distance to the nearest lip point), and
// its derivatives over the coordinates of the nodes involved: (node, segment
// start, segment end), or (node, vertex) when the nearest point is a vertex
// (then the last two entries stay zero).
void Simulation::pair_gap(const ContactPair& c, const Eigen::VectorXd& x, int nodes[3], contact::Vec6* grad,
                          contact::Mat6* hess) const {
    const Eigen::Vector2d p = x.segment<2>(2 * c.node);
    nodes[0] = c.node;
    if (c.segment >= 0) {
        // The distance to a segment's line is |signed gap|. Inside the other
        // skin the node is normally behind the segment (signed gap < 0); the
        // sign flip covers the rare tangled case where it is not.
        const LipSegment& sg = lip_segments_[c.segment];
        nodes[1] = sg.u;
        nodes[2] = sg.v;
        const double g = contact::signed_gap(p, x.segment<2>(2 * sg.u), x.segment<2>(2 * sg.v), grad, hess);
        if (g > 0.0) {
            if (grad) *grad = -*grad;
            if (hess) *hess = -*hess;
        }
        return;
    }
    // Nearest to a vertex c: g = -|p - c|, so dg/dp = -n, dg/dc = +n with
    // n = (p - c) / |p - c|; the second derivative is the change of n,
    // (I - n n^T) / |p - c|.
    nodes[1] = nodes[2] = c.vertex;
    const Eigen::Vector2d d = p - x.segment<2>(2 * c.vertex);
    const double len = d.norm();
    const Eigen::Vector2d n = d / len;
    if (grad) {
        grad->setZero();
        grad->segment<2>(0) = -n;
        grad->segment<2>(2) = n;
    }
    if (hess) {
        hess->setZero();
        const Eigen::Matrix2d P = (Eigen::Matrix2d::Identity() - n * n.transpose()) / len;
        hess->block<2, 2>(0, 0) = -P;
        hess->block<2, 2>(0, 2) = P;
        hess->block<2, 2>(2, 0) = P;
        hess->block<2, 2>(2, 2) = -P;
    }
}

// A penalty only notices overlap that exists at the end of a step. Contact
// measures how deep a lip node is inside other skin, so the only overlap it
// can miss is a node that went right through a piece of skin (a narrow flap,
// say) and out the other side within one step ("tunnelling"): at the end it
// is outside skin again, on the wrong side. So each trial step of the line
// search is checked continuously: did an undetected lip node pass into skin
// through one lip and out through another? Then the step is too long.
bool Simulation::tunnels(const Eigen::VectorXd& from, const Eigen::VectorXd& to) const {
    if (!contact_params_.enabled || lips_ != Lips::Contact || lip_segments_.empty()) return false;
    std::vector<char> detected(mesh_.vertex_count(), 0);
    for (const ContactPair& c : contact_pairs(to)) detected[c.node] = 1;

    // Broad phase: a uniform grid over the area the lips swept through.
    // Each segment is listed in every cell its swept bounding box touches;
    // a node then only checks the segments listed where it swept. Without
    // this, every node meets every segment: a million checks per trial step
    // on a sheet with many incisions.
    auto swept = [&](std::initializer_list<int> nodes, Eigen::Vector2d& lo, Eigen::Vector2d& hi) {
        lo = Eigen::Vector2d::Constant(kInf);
        hi = Eigen::Vector2d::Constant(-kInf);
        for (int v : nodes) {
            lo = lo.cwiseMin(from.segment<2>(2 * v)).cwiseMin(to.segment<2>(2 * v));
            hi = hi.cwiseMax(from.segment<2>(2 * v)).cwiseMax(to.segment<2>(2 * v));
        }
    };
    const size_t ns = lip_segments_.size();
    std::vector<Eigen::Vector2d> seg_lo(ns), seg_hi(ns);
    Eigen::Vector2d lo = Eigen::Vector2d::Constant(kInf), hi = Eigen::Vector2d::Constant(-kInf);
    for (size_t k = 0; k < ns; ++k) {
        swept({lip_segments_[k].u, lip_segments_[k].v}, seg_lo[k], seg_hi[k]);
        lo = lo.cwiseMin(seg_lo[k]);
        hi = hi.cwiseMax(seg_hi[k]);
    }
    if (!lo.allFinite() || !hi.allFinite()) return false;
    const double cell = std::max({mean_edge_, (hi - lo).maxCoeff() / 256.0, 1e-9});
    const int nx = static_cast<int>((hi.x() - lo.x()) / cell) + 1, ny = static_cast<int>((hi.y() - lo.y()) / cell) + 1;
    auto cell_of = [&](double v, double origin, int count) {
        return std::clamp(static_cast<int>((v - origin) / cell), 0, count - 1);
    };
    std::vector<std::vector<int>> grid(static_cast<size_t>(nx) * ny);
    for (size_t k = 0; k < ns; ++k)
        for (int j = cell_of(seg_lo[k].y(), lo.y(), ny); j <= cell_of(seg_hi[k].y(), lo.y(), ny); ++j)
            for (int i = cell_of(seg_lo[k].x(), lo.x(), nx); i <= cell_of(seg_hi[k].x(), lo.x(), nx); ++i)
                grid[static_cast<size_t>(j) * nx + i].push_back(static_cast<int>(k));

    std::vector<int> seen(ns, -1);  // last node that checked each segment (avoid repeats)
    for (int node : lip_nodes_) {
        if (detected[node]) continue;
        Eigen::Vector2d plo, phi;
        swept({node}, plo, phi);
        if (phi.x() < lo.x() || phi.y() < lo.y() || plo.x() > hi.x() || plo.y() > hi.y()) continue;
        const Eigen::Vector2d p0 = from.segment<2>(2 * node), p1 = to.segment<2>(2 * node);
        // When did it first pass into skin through a lip, and when did it
        // last pass out of skin through a lip? In, then out again later:
        // it went right through.
        double first_in = kInf, last_out = -kInf;
        for (int j = cell_of(plo.y(), lo.y(), ny); j <= cell_of(phi.y(), lo.y(), ny); ++j)
            for (int i = cell_of(plo.x(), lo.x(), nx); i <= cell_of(phi.x(), lo.x(), nx); ++i)
                for (int k : grid[static_cast<size_t>(j) * nx + i]) {
                    if (seen[k] == node) continue;
                    seen[k] = node;
                    const LipSegment& sg = lip_segments_[k];
                    if (sg.u == node || sg.v == node) continue;
                    if ((phi.array() < seg_lo[k].array()).any() || (plo.array() > seg_hi[k].array()).any()) continue;
                    contact::Crossing c[2];
                    const int n = contact::crossings(p0, p1, from.segment<2>(2 * sg.u), to.segment<2>(2 * sg.u),
                                                     from.segment<2>(2 * sg.v), to.segment<2>(2 * sg.v), c);
                    for (int q = 0; q < n; ++q) {
                        if (c[q].inward)
                            first_in = std::min(first_in, c[q].time);
                        else
                            last_out = std::max(last_out, c[q].time);
                    }
                }
        if (first_in < last_out - 1e-9) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// Freeing tangled lips
// ---------------------------------------------------------------------------
//
// Contact pushes a lip node back to the *nearest* lip. That is right for lips
// pressed together, but not once a whole corner of a flap lies on top of the
// skin beside it: its nodes are then nearest to different sides and are pushed
// different ways, and the corner stays stuck there, a triangular patch of
// doubled skin that no suture can pull straight. It gets there because the
// sheet is flat: a surgeon lifts a flap over the wound's edge and lays it
// down, the 2D sheet has to shove it past.
//
// Two remedies:
//  - Lifted: when a suture is tied across a gap, the skin first travels to
//    its new place with contact off, as if lifted, then is laid down.
//  - Freeing: skin found lying on other skin at equilibrium is pushed apart
//    with the energy  E = p h x (overlapping area).  Its force is a uniform
//    pressure p on every stretch of lip that lies on other skin, pushing that
//    lip back towards its own tissue. No "nearest" is involved, so all nodes
//    of a corner agree on the way out, and every step makes the overlap
//    smaller. The pressure rises until the overlap is gone; then contact
//    takes over again with lips that at most touch.
//
// Neither changes the equilibrium's equations: the final state is always a
// solution with contact on.

void Simulation::set_lips(Lips mode) {
    lips_ = mode;
    sorting_lips_ = true;  // until the skin is at rest
    pairs_valid_ = false;  // contact_pairs() depends on the mode
    free_iterations_ = 0;
    free_overlap_ = kInf;
    free_pressure_ = params_.shear_modulus + params_.fibre_stiffness;
    converged_ = false;
    stall_best_ = kInf;
    stall_count_ = 0;
}

void Simulation::lift_if_far(const Suture& s) {
    if (!contact_params_.enabled || !s.locked) return;
    const double gap = (strip_point(s.bite_a, dofs()) - strip_point(s.bite_b, dofs())).norm();
    if (gap - s.rest_length > kLiftDistance) set_lips(Lips::Lifted);
}

bool Simulation::tangled() const {
    if (lip_segments_.empty()) return false;
    const Eigen::Map<const Eigen::Matrix2Xd> pos(x_.data(), 2, mesh_.vertex_count());
    const TriangleLocator locator(pos, mesh_.triangles);
    // Pressed lips overlap by hundredths of a mm, far less than an element, so
    // no vertex inside the skin is ever covered by other skin. In a tangle some
    // are, or a lip lies deep in other skin.
    for (int v = 0; v < mesh_.vertex_count(); ++v) {
        if (vertex_elements_[v].empty()) continue;
        if (lip_length_[v] <= 0.0 && locator.locate(pos.col(v), nullptr, -1e-3, v) >= 0) return true;
    }
    for (const ContactPair& c : contact_pairs(x_))
        if (-c.gap > kTangleDepth) return true;
    return false;
}

double Simulation::overlap_gradient(const Eigen::VectorXd& x, double pressure, Eigen::VectorXd& g) const {
    const Eigen::Map<const Eigen::Matrix2Xd> pos(x.data(), 2, mesh_.vertex_count());
    const TriangleLocator locator(pos, mesh_.triangles);
    constexpr int n = 4;  // sample points per lip edge
    double overlapped = 0.0;
    for (const LipSegment& s : lip_segments_) {
        const Eigen::Vector2d u = pos.col(s.u), v = pos.col(s.v), along = v - u;
        const Eigen::Vector2d inward(-along.y(), along.x());  // towards its own tissue, |inward| = length
        for (int k = 0; k < n; ++k) {
            const double t = (k + 0.5) / n;
            // Skip the lip's own triangle: it is the only one of its own skin
            // that a point inside the edge touches, and it has u as a corner.
            if (locator.locate(u + t * along, nullptr, -1e-3, s.u) < 0) continue;
            const Eigen::Vector2d f = pressure * params_.thickness / n * inward;
            g.segment<2>(2 * s.u) -= (1.0 - t) * f;
            g.segment<2>(2 * s.v) -= t * f;
            overlapped += along.norm() / n;
        }
    }
    for (int i = 0; i < g.size(); ++i)
        if (fixed_[i]) g[i] = 0.0;
    return overlapped;
}

ContactInfo Simulation::contact_info() const {
    ContactInfo info;
    info.node_pressure = Eigen::VectorXd::Zero(mesh_.vertex_count());
    // Pressure = k_c x overlap. Both passes see (about) the same overlap from
    // either side, each carrying half the force, so this is the pressure
    // between the lips.
    for (const ContactPair& c : contact_pairs(x_)) {
        const double pressure = contact_params_.stiffness * -c.gap;
        info.node_pressure[c.node] = pressure;
        info.max_pressure = std::max(info.max_pressure, pressure);
        info.max_overlap = std::max(info.max_overlap, -c.gap);
        info.total_force += contact_weight(c.node) * -c.gap;
        ++info.pairs;
    }
    return info;
}

// ---------------------------------------------------------------------------
// Newton's method
// ---------------------------------------------------------------------------

namespace {

// Square root of a symmetric positive semi-definite 2x2 matrix.
Eigen::Matrix2d sqrt_psd(const Eigen::Matrix2d& K) {
    const double s = std::sqrt(std::max(0.0, K.determinant()));
    const double t = std::sqrt(std::max(0.0, K.trace() + 2.0 * s));
    if (!(t > 0.0)) return Eigen::Matrix2d::Zero();
    return (K + s * Eigen::Matrix2d::Identity()) / t;
}

// [A V; V^T -I], its lower triangle only below A. V has m columns.
SparseMatrix with_ties(const SparseMatrix& A, const std::vector<Eigen::Triplet<double>>& ties, int m) {
    if (m == 0) return A;
    const int n = static_cast<int>(A.cols());
    SparseMatrix V(m, n);  // transposed: row = extra unknown
    std::vector<Eigen::Triplet<double>> t;
    t.reserve(ties.size());
    for (const auto& e : ties) t.emplace_back(e.col(), e.row(), e.value());
    V.setFromTriplets(t.begin(), t.end());
    SparseMatrix M(n + m, n + m);
    M.resizeNonZeros(A.nonZeros() + V.nonZeros() + m);
    int k = 0;
    int* outer = M.outerIndexPtr();
    auto put = [&](int row, double value) {
        M.innerIndexPtr()[k] = row;
        M.valuePtr()[k++] = value;
    };
    for (int j = 0; j < n; ++j) {
        outer[j] = k;
        for (SparseMatrix::InnerIterator e(A, j); e; ++e) put(static_cast<int>(e.row()), e.value());
        for (SparseMatrix::InnerIterator e(V, j); e; ++e) put(n + static_cast<int>(e.row()), e.value());
    }
    for (int j = n; j < n + m; ++j) {
        outer[j] = k;
        put(j, -1.0);
    }
    outer[n + m] = k;
    return M;
}

}  // namespace

StepInfo Simulation::step(int max_iterations) {
    if (solved_.size() == 0) return solve(max_iterations);
    // Another shape is being shown: put it aside while the solver works on its own.
    x_.swap(solved_);
    Eigen::VectorXd shown;
    shown.swap(solved_);
    const StepInfo info = solve(max_iterations);
    show(shown);
    return info;
}

StepInfo Simulation::solve(int max_iterations) {
    if (converged_) {
        StepInfo idle = last_info_;
        idle.iterations = 0;
        idle.line_search_cuts = 0;
        return idle;
    }

    StepInfo info;
    // Lifted skin only needs to be roughly in place before it is laid down.
    const double tol = residual_tolerance() * (lips_ == Lips::Lifted ? std::max(1.0, 1e-4 / rest_tolerance_) : 1.0);
    const double max_step = kMaxStepFraction * max_edge_;

    auto free_gradient = [this](const Eigen::VectorXd& x) {
        Eigen::VectorXd g = gradient(x);
        for (int i = 0; i < g.size(); ++i)
            if (fixed_[i]) g[i] = 0.0;  // pinned dofs feel no net force by definition
        return g;
    };

    Eigen::VectorXd g = free_gradient(x_);
    double E = energy(x_);
    info.residual = max_node_force(g);
    // The overlap's push is not in g: skin with a tangle to free is not at rest.
    if (lips_ == Lips::Freeing) info.residual = std::max(info.residual, 2.0 * tol);

    for (int it = 0; it < max_iterations && info.residual > tol; ++it) {
        // 1. Newton direction: solve H d = -g. The quadratic model of E around x
        //    has its minimum at x + d.
        //
        //    Newton only converges quadratically with the *exact* Hessian, so
        //    try that first. LDL^T factorization reveals whether H is positive
        //    definite (all pivots D > 0); only then is d guaranteed downhill.
        //    Usually it is, even when a few compressed elements are individually
        //    unstable, because tethers, pins and neighbours stabilise them.
        //
        //    Grabs and sutures tie every pair of nodes of their patches together,
        //    H = A + sum U K U^T (U: patch weights, K: the 2x2 spring), which
        //    would be dense blocks. Each instead gets two extra unknowns, with
        //    V = U K^(1/2):
        //      [ A    V ] [d]   [-g]
        //      [ V^T -I ] [y] = [ 0]
        //    The second row says y = V^T d, so the first is (A + V V^T) d = -g:
        //    the same step, but sparse. This matrix has one negative pivot per
        //    extra unknown, and no other exactly when H, springs included, is
        //    positive definite (Haynsworth's inertia additivity).
        const bool freeing = lips_ == Lips::Freeing;
        Eigen::VectorXd push;  // the overlap's share of the gradient
        if (freeing) {
            push = -g;
            const double overlap = overlap_gradient(x_, free_pressure_, g);
            // Not shrinking: push harder (up to ~1000 times the skin's stiffness).
            if (overlap > 0.95 * free_overlap_ && free_iterations_ < 40) free_pressure_ *= 1.25;
            free_overlap_ = overlap;
            push += g;
        }
        const int m = 2 * static_cast<int>(grabs_.size() + sutures_.size());
        std::vector<Eigen::Triplet<double>> ties;  // V, by columns
        {
            int col = 0;
            auto tie = [&](const std::vector<int>& nodes, const std::vector<double>& weights, const Eigen::Matrix2d& K) {
                const Eigen::Matrix2d root = sqrt_psd(K);
                for (size_t a = 0; a < nodes.size(); ++a)
                    for (int i = 0; i < 2; ++i)
                        for (int j = 0; j < 2; ++j) {
                            const int dof = 2 * nodes[a] + i;
                            if (!fixed_[dof]) ties.emplace_back(dof, col + j, weights[a] * root(i, j));
                        }
                col += 2;
            };
            for (const auto& [id, gr] : grabs_) tie(gr.nodes, gr.weights, grab_stiffness(grab_point(gr, x_) - gr.target));
            for (const auto& [id, su] : sutures_) {
                std::vector<int> nodes;
                std::vector<double> c;
                suture_terms(su, nodes, c);
                tie(nodes, c, suture_stiffness(strip_point(su.bite_a, x_) - strip_point(su.bite_b, x_), su.rest_length, su.pull));
            }
        }

        SolverCache::Impl& cache = cache_.get();
        Eigen::VectorXd d;
        auto try_solve = [&](const SparseMatrix& A) {
            if (!cache.ldlt.factorize(with_ties(A, ties, m), cache.pool()) || cache.ldlt.negative_pivots() != m) return false;
            Eigen::VectorXd rhs = Eigen::VectorXd::Zero(x_.size() + m);
            rhs.head(x_.size()) = -g;
            d = cache.ldlt.solve(rhs).head(x_.size());
            return d.allFinite();
        };

        // Where it just failed it will most likely fail again: save the attempt.
        SparseMatrix H;
        bool solved = false;
        if (cache.exact_wait > 0) {
            --cache.exact_wait;
        } else {
            H = constrained_hessian(x_, /*project_psd=*/false);
            solved = try_solve(H);
            if (!solved) cache.exact_wait = 2;
        }
        if (!solved) {
            // Not positive definite: fall back to per-element PSD projection,
            // which is always safe but converges only linearly.
            info.projected = true;
            H = constrained_hessian(x_, /*project_psd=*/true);
            solved = try_solve(H);
        }
        const double diag_scale = std::max(1e-12, H.diagonal().cwiseAbs().maxCoeff());
        for (double shift = 1e-8 * diag_scale; !solved && shift < 1e3 * diag_scale; shift *= 100.0) {
            // Still singular (e.g. no tethers and no pins: the whole sheet can
            // slide for free). Add a small multiple of the identity. This is the
            // Levenberg-Marquardt idea: a bit of "gradient descent" mixed in.
            SparseMatrix I(H.rows(), H.cols());
            I.setIdentity();
            info.regularized = true;
            solved = try_solve(H + shift * I);
        }
        if (!solved) d = -g / diag_scale;

        // 2. Step clamp: Newton's quadratic model is only trustworthy nearby.
        //    What matters is how much each triangle changes, not how far it
        //    travels, so no edge may change by more than a fraction of its
        //    length per iteration, whatever its size (the mesh is graded). A
        //    looser cap on the travel itself keeps contact in view.
        double largest = 0.0;
        for (int i = 0; i < mesh_.vertex_count(); ++i) largest = std::max(largest, d.segment<2>(2 * i).norm());
        double change = 0.0;
        for (const Edge& e : edges_) {
            const Eigen::Vector2d now = x_.segment<2>(2 * e[1]) - x_.segment<2>(2 * e[0]);
            const Eigen::Vector2d by = d.segment<2>(2 * e[1]) - d.segment<2>(2 * e[0]);
            change = std::max(change, std::sqrt(by.squaredNorm() / std::max(now.squaredNorm(), 1e-24)));
        }
        const double clamp = std::max({1.0, largest / max_step, change / kMaxEdgeChange});
        if (clamp > 1.0) d /= clamp;

        if (freeing) {
            // Line search with the push held constant over the step (a dead
            // load, whose energy is push . displacement): its true energy, the
            // overlapping area, is costly and changes in jumps. The skin's own
            // energy must be searched, because collagen stiffens
            // exponentially: a step a little too long costs not a few percent
            // but hundreds of orders of magnitude.
            const double along = g.dot(d), push_along = push.dot(d);
            double alpha = 1.0;
            bool moved = false;
            for (int cut = 0; cut <= kMaxLineSearchCuts && !moved; ++cut) {
                const Eigen::VectorXd x_new = x_ + alpha * d;
                const double E_new = energy(x_new);
                moved = std::isfinite(E_new) && E_new + alpha * push_along <= E + kArmijo * alpha * along;
                if (moved) {
                    x_ = x_new;
                } else {
                    alpha *= 0.5;
                    ++info.line_search_cuts;
                }
            }
            ++info.iterations;
            // Free, or not to be freed: back to contact either way.
            if (++free_iterations_ >= kFreeIterations || !moved) {
                set_lips(Lips::Contact);
            } else {
                lips_ = Lips::Contact;  // tangled() measures with contact on
                pairs_valid_ = false;
                if (tangled()) lips_ = Lips::Freeing;
                pairs_valid_ = false;
                if (lips_ == Lips::Contact) set_lips(Lips::Contact);
            }
            g = free_gradient(x_);
            E = energy(x_);
            info.residual = std::max(max_node_force(g), 2.0 * tol);  // not at rest yet
            continue;
        }

        // Safety net: d must point downhill (slope = dE/dalpha < 0).
        double slope = g.dot(d);
        if (!(slope < 0.0)) {
            d = -g;
            largest = max_node_force(d);
            if (largest > max_step) d *= max_step / largest;
            slope = g.dot(d);
        }

        // 3. Backtracking line search: halve the step until the energy drops by
        //    at least a small fraction of what the slope predicts (Armijo rule).
        //    A step that inverts an element has E = infinity and is rejected.
        //
        //    Near equilibrium the predicted decrease can be smaller than the
        //    rounding error of E itself (doubles carry ~16 significant digits,
        //    so E = 13.2 is only known to ~1e-15). Comparing energies then is a
        //    coin toss. In that regime we judge by the residual force instead,
        //    which is still computed accurately.
        Eigen::VectorXd x_try;
        Eigen::VectorXd g_try;
        double E_try = kInf;
        auto line_search = [&](const Eigen::VectorXd& dir, double dir_slope) {
            const bool energy_unreliable = -dir_slope < kEnergyRoundoff * std::max(1.0, std::abs(E));
            double alpha = 1.0;
            for (int cut = 0; cut <= kMaxLineSearchCuts; ++cut) {
                x_try = x_ + alpha * dir;
                E_try = energy(x_try);
                // A step that pushes a lip right through another is as illegal
                // as one that turns a triangle inside out.
                if (std::isfinite(E_try) && tunnels(x_, x_try)) E_try = kInf;
                bool accepted = false;
                if (energy_unreliable) {
                    if (std::isfinite(E_try)) {
                        g_try = free_gradient(x_try);
                        accepted = max_node_force(g_try) < info.residual;
                    }
                } else {
                    accepted = E_try <= E + kArmijo * alpha * dir_slope;
                }
                if (accepted) return true;
                alpha *= 0.5;
                ++info.line_search_cuts;
            }
            return false;
        };
        bool accepted = line_search(d, slope);
        if (!accepted && contact_params_.enabled && !lip_segments_.empty()) {
            // Contact makes the energy only piecewise smooth: where a lip
            // node is equally near two parts of the other lip, it has a kink.
            // Sitting on one, the Newton direction (built from one side's
            // curvature) can climb on the other side however short the step.
            // Steepest descent always goes downhill: try it before giving up.
            Eigen::VectorXd sd = -g;
            const double big = max_node_force(sd);
            if (big > max_step) sd *= max_step / big;
            accepted = line_search(sd, g.dot(sd));
        }
        if (!accepted) {
            // No downhill step exists at floating-point precision: we are as
            // close to equilibrium as doubles allow. Stop rather than spin.
            info.stalled = true;
            break;
        }

        x_ = x_try;
        E = E_try;
        g = free_gradient(x_);
        info.residual = max_node_force(g);
        ++info.iterations;
        // Still getting somewhere? A healthy Newton solve cuts the residual
        // by far more than a tenth in a few iterations; one that has not in
        // kStallIterations (about a dozen frames) is going nowhere, and it
        // would otherwise cost every frame from now on (until the next change).
        if (info.residual < 0.9 * stall_best_) {
            stall_best_ = info.residual;
            stall_count_ = 0;
        } else if (++stall_count_ >= kStallIterations) {
            info.stalled = true;
            break;
        }
    }

    info.energy = E;
    info.converged = info.residual <= tol || info.stalled;
    converged_ = info.converged;
    if (converged_ && contact_params_.enabled) {
        if (lips_ == Lips::Lifted) {
            set_lips(Lips::Contact);  // lay it down
            info.converged = false;
        }
        if (free_attempts_ < kFreeAttempts && tangled()) {
            const int attempts = free_attempts_ + 1;
            set_lips(Lips::Freeing);
            free_attempts_ = attempts;
            info.converged = false;
        }
    }
    // At equilibrium, a suture pulled beyond its thread's strength snaps;
    // the sheet then has to settle again.
    if (converged_ && info.converged && snap_overloaded_suture()) info.converged = false;
    if (converged_ && info.converged) sorting_lips_ = false;
    last_info_ = info;
    return info;
}

}  // namespace skinsim
