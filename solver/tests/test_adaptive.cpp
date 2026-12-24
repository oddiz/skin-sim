// The adaptive mesh: size field, graded meshing, and refinement that follows
// the skin's deformation without changing what the skin does.
#include <doctest/doctest.h>

#include <algorithm>
#include <cmath>

#include "skinsim/sheet.hpp"

using namespace skinsim;
using V = Eigen::Vector2d;

namespace {

const SheetGeometry kGeometry{100.0, 60.0, 2.5};

TissueParams skin() {  // the app's default skin
    TissueParams p;
    p.stiffening = 4.0;
    p.fibre_stiffness = 0.05;
    p.fibre_nonlinearity = 5.0;
    p.fibre_dispersion = 0.15;
    p.prestretch_along = 1.08;
    p.prestretch_across = 1.03;
    p.wrinkling = 0.9;
    return p;
}

double worst_angle(const TriMesh& m) {
    double a = 180.0;
    for (const Triangle& t : m.triangles)
        a = std::min(a, min_angle_deg(m.rest_positions.col(t[0]), m.rest_positions.col(t[1]), m.rest_positions.col(t[2])));
    return a;
}

double area(const TriMesh& m) {
    double a = 0.0;
    for (const Triangle& t : m.triangles)
        a += signed_area(m.rest_positions.col(t[0]), m.rest_positions.col(t[1]), m.rest_positions.col(t[2]));
    return a;
}

double longest_displayed_edge(const Sheet& s) {
    double l = 0.0;
    for (const Edge& e : unique_edges(s.mesh()))
        l = std::max(l, (s.simulation().positions().col(e[1]) - s.simulation().positions().col(e[0])).norm());
    return l;
}

// Pull the skin at the origin by d; returns the settled grab.
GrabInfo pull(Sheet& s, const V& d) {
    s.simulation().grab(1, V(0, 0));
    for (int k = 1; k <= 5; ++k) {
        s.simulation().move_grab(1, d * (k / 5.0));
        CHECK(s.settle());
    }
    return s.simulation().grab_info().front();
}

}  // namespace

TEST_CASE("size field: requests, grading, interpolation") {
    SizeField f(kGeometry);
    CHECK(f.at(V(3, 4)) == doctest::Approx(2.5));
    f.request(V(0, 0), 0.5);
    f.grade(0.3);
    CHECK(f.at(V(0, 0)) < 0.65);
    CHECK(f.at(V(20, 0)) == doctest::Approx(2.5));
    // Grows by 0.3 mm per mm (the sweeps measure distance to within 8%).
    CHECK(f.at(V(4, 0)) == doctest::Approx(0.5 + 0.3 * 4).epsilon(0.1));
    CHECK(f.at(V(2, 3)) == doctest::Approx(0.5 + 0.3 * std::sqrt(13.0)).epsilon(0.1));
    CHECK(SizeField(kGeometry).max_ratio_over(f) > 4.0);
    CHECK(f.max_ratio_over(SizeField(kGeometry)) <= doctest::Approx(1.0));
}

TEST_CASE("graded mesh: fine where asked, coarse elsewhere, good angles throughout") {
    SizeField f(kGeometry);
    f.request(V(10, 5), 0.32);
    f.grade(kSizeGrading);
    const TriMesh m = mesh_sheet(kGeometry, CutGraph{}, {}, f);
    CHECK(area(m) == doctest::Approx(6000.0).epsilon(1e-9));
    CHECK(worst_angle(m) > 24.0);
    double near = 1e300, far = 1e300;
    for (const Edge& e : unique_edges(m)) {
        const V a = m.rest_positions.col(e[0]), b = m.rest_positions.col(e[1]);
        double& shortest = (0.5 * (a + b) - V(10, 5)).norm() < 1.0 ? near : far;
        if ((0.5 * (a + b) - V(10, 5)).norm() > 1.0 && (0.5 * (a + b) - V(10, 5)).norm() < 12.0) continue;
        shortest = std::min(shortest, (b - a).norm());
    }
    CHECK(near < 0.7);  // the finest level is a quarter of 2.5 mm
    CHECK(far > 1.2);
    CHECK(m.vertex_count() < 1.5 * mesh_sheet(kGeometry, CutGraph{}).vertex_count());
}

TEST_CASE("adapting: a hard pull refines the mesh; letting go coarsens it again") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    CHECK(s.settle());
    const int before = s.mesh().vertex_count();
    GrabParams g;
    g.max_force = 15.0;
    s.simulation().set_grab_params(g);
    pull(s, V(0, -15));
    CHECK(s.mesh().vertex_count() > before + 200);
    CHECK(worst_angle(s.mesh()) > 20.0);
    CHECK(longest_displayed_edge(s) < 1.45 * kGeometry.element_size);
    CHECK(s.simulation().min_area_ratio() > 0.0);
    s.simulation().release_all_grabs();
    CHECK(s.settle());
    CHECK(s.mesh().vertex_count() < 1.3 * before);
}

TEST_CASE("adapting: the pull comes out as on a uniformly fine mesh") {
    auto run = [](double element, bool adaptive) {
        Sheet s(SheetGeometry{60.0, 40.0, element});
        s.simulation().set_params(skin());
        AdaptParams a;
        a.enabled = adaptive;
        s.set_adapt_params(a);
        return (pull(s, V(0, -12)).point).norm();
    };
    const double reference = run(0.5, false), coarse = run(2.5, false), adapted = run(2.5, true);
    MESSAGE("skin moved " << coarse << " mm (coarse), " << adapted << " mm (adaptive), " << reference << " mm (0.5 mm)");
    CHECK(std::abs(adapted - reference) < 0.015 * reference);
    CHECK(std::abs(adapted - reference) < 0.5 * std::abs(coarse - reference));
}

TEST_CASE("adapting: a held grab keeps its finger and its force across re-meshing") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    s.simulation().grab(1, V(4, 3));
    s.simulation().move_grab(1, V(10, -2));
    s.settle();
    const GrabInfo a = s.simulation().grab_info().front();
    // Force several re-meshes of the same state.
    for (int k = 0; k < 3; ++k) {
        REQUIRE(s.cut_rest({V(-40, 20 - 3 * k), V(-36, 20 - 3 * k)}) > 0);
        s.settle();
    }
    const GrabInfo b = s.simulation().grab_info().front();
    CHECK((a.target - b.target).norm() < 1e-9);
    CHECK((a.point - b.point).norm() < 0.05);
    CHECK(b.force == doctest::Approx(a.force).epsilon(0.02));
}

TEST_CASE("adapting: a thread being pulled stays in the hand across a re-mesh") {
    auto run = [](bool remesh) {
        Sheet s(kGeometry);
        s.simulation().set_params(skin());
        REQUIRE(s.cut_rest({V(-10, 0), V(10, 0)}) > 0);
        REQUIRE(s.settle());
        MaterialPoint a, b;
        V pa, pb;
        REQUIRE(s.simulation().current_position_at_rest(V(0, 3), pa));
        REQUIRE(s.simulation().current_position_at_rest(V(0, -3), pb));
        REQUIRE(s.simulation().material_point_at(pa, a));
        REQUIRE(s.simulation().material_point_at(pb, b));
        const int id = s.simulation().add_loose_suture(a, b, 4);
        s.simulation().set_suture_drawn(id, 2.0);
        s.settle();
        if (remesh) REQUIRE(s.cut_rest({V(-40, 20), V(-36, 20)}) > 0);
        s.simulation().set_suture_drawn(id, 4.0);
        s.settle();
        s.simulation().lock_suture(id);
        s.settle();
        return s.simulation().suture_info().front();
    };
    const SutureInfo plain = run(false), remeshed = run(true);
    CHECK(remeshed.slid == doctest::Approx(plain.slid).epsilon(1e-6));
    CHECK(remeshed.rest_length == doctest::Approx(plain.rest_length).epsilon(0.02));
    CHECK(remeshed.force == doctest::Approx(plain.force).epsilon(0.05));
}

TEST_CASE("adapting: the vertex budget holds") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    AdaptParams a;
    a.strain_error = 0.002;
    a.max_vertices = 3000;
    s.set_adapt_params(a);
    pull(s, V(0, -12));
    CHECK(s.mesh().vertex_count() < 4000);
}

TEST_CASE("adapting comes to rest: no flicker between meshes") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    REQUIRE(s.cut_rest({V(-15, 0), V(15, 0)}) > 0);
    s.simulation().grab(1, V(0, -2));
    s.simulation().move_grab(1, V(0, -14));
    REQUIRE(s.settle());
    for (int k = 0; k < 50; ++k) {
        CHECK(s.simulation().step(5).iterations == 0);
        CHECK_FALSE(s.adapt());
    }
}

// ---------------------------------------------------------------------------
// Closing a wound: flap corners must not stay stuck on the skin beside them
// ---------------------------------------------------------------------------

namespace {

TissueParams cheek() {  // game/presets/02_face_cheek.json, free edges
    TissueParams p;
    p.shear_modulus = 0.03;
    p.stiffening = 3.0;
    p.thickness = 1.5;
    p.tether_stiffness = 0.0005;
    p.pin_boundary = false;
    p.fibre_angle = 35.0;
    p.fibre_stiffness = 0.03;
    p.fibre_nonlinearity = 4.0;
    p.fibre_dispersion = 0.18;
    p.prestretch_along = 1.06;
    p.prestretch_across = 1.03;
    p.wrinkling = 0.9;
    return p;
}

void raise_rhomboid(Sheet& s, double degrees) {
    s.simulation().set_params(cheek());
    REQUIRE(s.settle());
    const double a = degrees * 3.14159265358979 / 180.0;
    REQUIRE(s.make_flap(design_flap(FlapType::Rhomboid, V(0, 0), V(std::cos(a), std::sin(a)), 20.0), 6.0) == 1);
    REQUIRE(s.settle());
}

}  // namespace

TEST_CASE("closing a rhomboid flap leaves no corner stuck on other skin") {
    for (double degrees : {0.0, 135.0}) {
        CAPTURE(degrees);
        Sheet s(SheetGeometry{110.0, 80.0, 2.5});
        raise_rhomboid(s, degrees);
        s.tie_key_sutures(0, 0.0, 0);
        CHECK(s.settle());
        CHECK_FALSE(s.simulation().tangled());
        const ContactInfo c = s.simulation().contact_info();
        MESSAGE(degrees << " deg: " << s.mesh().vertex_count() << " vertices, contact up to " << c.max_pressure * 1000.0
                        << " kPa");
        CHECK(c.max_pressure < 1.0);  // MPa; a stuck corner is wedged in at 10 and more
        for (const SutureInfo& i : s.simulation().suture_info()) CHECK(i.force < 3.0);  // N
    }
}

TEST_CASE("closing by hand, stitch by stitch, leaves no corner stuck either") {
    Sheet s(SheetGeometry{110.0, 80.0, 2.5});
    raise_rhomboid(s, 135.0);
    for (int id : s.tie_key_sutures(0, 0.0, 0, /*loose=*/true)) {
        for (double mm = 2.0; mm < 40.0; mm += 2.0) {
            s.simulation().set_suture_drawn(id, mm);
            s.settle(60);
            for (const SutureInfo& i : s.simulation().suture_info())
                if (i.id == id && i.rest_length <= i.bites) mm = 100.0;  // the edges can meet
        }
        s.simulation().lock_suture(id);
        CHECK(s.settle());
        CHECK_FALSE(s.simulation().tangled());
    }
}

TEST_CASE("skin pushed onto other skin is freed") {
    // Start from a corner of a flap lying 3 mm deep on its neighbour.
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    REQUIRE(s.cut_rest({V(-8, 8), V(0, -6), V(8, 8)}) > 0);  // a V-shaped flap
    Eigen::VectorXd x = s.simulation().dofs();
    const TriMesh& m = s.mesh();
    std::vector<char> flap(m.vertex_count(), 0);
    for (const Triangle& t : m.triangles) {
        const V c = (m.rest_positions.col(t[0]) + m.rest_positions.col(t[1]) + m.rest_positions.col(t[2])) / 3.0;
        if (c.y() < 8.0 && c.y() > -6.0 + 14.0 / 8.0 * std::abs(c.x()))
            for (int v : t) flap[v] = 1;
    }
    for (int v = 0; v < m.vertex_count(); ++v)
        if (flap[v]) x[2 * v + 1] -= 3.0 * std::max(0.0, 8.0 - m.rest_positions(1, v)) / 14.0;
    s.simulation().set_dofs(x);
    REQUIRE(s.simulation().tangled());
    CHECK(s.settle());
    CHECK_FALSE(s.simulation().tangled());
}

TEST_CASE("freeing a tangle never blows up in exponentially stiffening skin") {
    // Forehead skin, an A-T flap towards the brow: its corners land on other
    // skin, and collagen's exponential punishes an overlong step on the way out.
    TissueParams p = cheek();
    p.shear_modulus = 0.040;
    p.thickness = 1.8;
    p.tether_stiffness = 0.0008;
    p.fibre_angle = 0.0;
    Sheet s(SheetGeometry{120.0, 80.0, 2.5});
    s.simulation().set_params(p);
    REQUIRE(s.settle());
    REQUIRE(s.make_flap(design_flap(FlapType::ATPlasty, V(0, 8), V(0, -1), 18.0), 6.0) == 1);
    REQUIRE(s.settle());
    s.tie_key_sutures(0, 0.0, 4);
    bool rested = false;
    for (int i = 0; i < 100 && !rested; ++i) {
        const StepInfo info = s.simulation().step(5);
        if (i > 3) CHECK(info.energy < 200.0);  // N mm; about 44 at rest
        rested = !s.adapt() && info.converged;
    }
    CHECK(rested);
    CHECK_FALSE(s.simulation().tangled());
    CHECK(s.simulation().triangle_field(Field::MaxPrincipalStress).allFinite());
}

// ---------------------------------------------------------------------------
// What is shown while the solver works (Sheet::present)
// ---------------------------------------------------------------------------

TEST_CASE("tying a stitch: the flap shown glides into place, it does not quiver") {
    // The same stitches, showing the solver's trials or the glide. "Quiver":
    // how far any point goes back on its own last move, summed over the frames.
    auto quiver = [](bool glide, Eigen::VectorXd& end) {
        Sheet s(SheetGeometry{110.0, 80.0, 2.5});
        raise_rhomboid(s, 135.0);
        s.present(0.02);
        std::vector<V> points;  // off the incisions, so that each stays on its side
        for (double y = -25.37; y < 25.0; y += 2.0)
            for (double x = -30.41; x < 30.0; x += 2.0) {
                V p;
                if (s.simulation().current_position_at_rest(V(x, y), p)) points.emplace_back(x, y);
            }
        auto shown = [&] {
            std::vector<V> out(points.size(), V::Zero());
            for (size_t i = 0; i < points.size(); ++i) s.simulation().current_position_at_rest(points[i], out[i]);
            return out;
        };
        std::vector<double> back(points.size(), 0.0);
        for (const auto& [entry, exit] : s.flap(0).key_sutures) {
            SutureRecord r;
            r.rest_a = r.inside_a = entry;
            r.rest_b = r.inside_b = exit;
            REQUIRE(s.simulation().restore_suture(r) > 0);
            std::vector<V> before = shown(), last(points.size(), V::Zero());
            bool moving = true;
            for (int frame = 0; frame < 400 && moving; ++frame) {
                const bool rest = s.simulation().step(2).converged;
                const bool changed = s.adapt();
                moving = (glide && s.present(0.02)) || changed || !rest;
                const std::vector<V> now = shown();
                for (size_t i = 0; i < points.size(); ++i) {
                    const V move = now[i] - before[i];
                    if (move.dot(last[i]) < 0.0) back[i] += std::min(move.norm(), last[i].norm());
                    last[i] = move;
                }
                before = now;
            }
            CHECK_FALSE(moving);
        }
        // At rest the picture is the solution, not something near it.
        CHECK(Eigen::Map<const Eigen::VectorXd>(s.simulation().positions().data(), s.simulation().dofs().size()) ==
              s.simulation().dofs());
        end = s.simulation().dofs();
        return *std::max_element(back.begin(), back.end());
    };
    Eigen::VectorXd end_raw, end_glide;
    const double raw = quiver(false, end_raw), glide = quiver(true, end_glide);
    MESSAGE("quiver " << raw << " mm (solver's trials), " << glide << " mm (as shown)");
    CHECK(glide < 0.5);
    CHECK(glide < 0.3 * raw);
    CHECK(end_raw == end_glide);  // showing changes nothing about the answer
}

TEST_CASE("a dragged grab is shown as solved, without lag") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    REQUIRE(s.settle());
    s.present(0.02);
    s.simulation().grab(1, V(0, 0));
    for (int k = 1; k <= 40; ++k) {
        s.simulation().move_grab(1, V(0.3 * k, 0));
        s.simulation().step(3);
        s.adapt();
        CHECK_FALSE(s.present(0.02));
    }
}

TEST_CASE("forces come from the solver's state while another shape is shown") {
    Sheet s(kGeometry);
    s.simulation().set_params(skin());
    Simulation& sim = s.simulation();
    sim.grab(1, V(0, 0));
    sim.move_grab(1, V(5, 0));
    REQUIRE(s.settle());
    Simulation& now = s.simulation();
    const Eigen::VectorXd solved = now.dofs();
    const GrabInfo before = now.grab_info().front();
    Eigen::VectorXd rest(solved.size());
    for (int v = 0; v < s.mesh().vertex_count(); ++v) rest.segment<2>(2 * v) = s.mesh().rest_positions.col(v);
    now.show(rest);
    CHECK(now.positions().col(0) == s.mesh().rest_positions.col(0));
    CHECK(now.dofs() == solved);
    CHECK(now.grab_info().front().force == doctest::Approx(before.force));
    CHECK(now.grab_info().front().point.norm() < 0.1);
    CHECK(now.step(5).iterations == 0);  // showing does not disturb the solution
    now.show({});
    CHECK(now.positions().col(0) == solved.head<2>());
}
