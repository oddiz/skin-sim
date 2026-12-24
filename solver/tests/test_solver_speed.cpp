// The solver's speed-ups must not change its answers. Each fast path is
// checked against the plain (slow, obviously correct) computation:
//  - constrained_hessian() (pattern built once, values written into it)
//    against hessian() with the pinned rows/columns removed by hand,
//  - the per-element wrinkling cache against a fresh Simulation after the
//    tissue parameters change (the cache must not serve stale states),
//  - the multi-core element loops: repeated calls give bit-identical results.

#include <doctest/doctest.h>

#include <cmath>

#include "skinsim/excision.hpp"
#include "skinsim/sheet.hpp"

using namespace skinsim;

namespace {

using V = Eigen::Vector2d;

TissueParams living_skin() {
    TissueParams p;
    p.stiffening = 4.0;
    p.fibre_angle = 0.0;
    p.fibre_stiffness = 0.05;
    p.fibre_nonlinearity = 5.0;
    p.fibre_dispersion = 0.15;
    p.prestretch_along = 1.08;
    p.prestretch_across = 1.03;
    p.undermined_tether = 0.05;
    p.wrinkling = 0.9;
    return p;
}

Eigen::VectorXd dofs(const Simulation& sim) {
    const auto P = sim.positions();
    Eigen::VectorXd x(2 * P.cols());
    for (int i = 0; i < P.cols(); ++i) x.segment<2>(2 * i) = P.col(i);
    return x;
}

// A fusiform excision closed by one suture, pulled on by a grab: elements in
// every state (taut, wrinkled at the ends, slack), sutures and lip contact all
// contribute to the Hessian.
struct Scene {
    Sheet sheet{SheetGeometry{60.0, 40.0, 2.5}};
    Scene() {
        Simulation& sim = sheet.simulation();
        sim.set_params(living_skin());
        const Polyline o = fusiform_outline(V(-12, 0), V(12, 0), 3.0, 30.0);
        REQUIRE(sheet.cut_rest(o) > 0);
        REQUIRE(sheet.excise_rest(V(0, 0)) == 1);
        Simulation& s = sheet.simulation();  // a new mesh: a new Simulation
        MaterialPoint a, b;
        REQUIRE(s.material_point_at(V(0, 6.0), a));
        REQUIRE(s.material_point_at(V(0, -6.0), b));
        REQUIRE(s.add_suture(a, b) > 0);
        REQUIRE(s.grab(1, V(-20, 10)));
        s.move_grab(1, V(-24, 13));
        for (int frame = 0; frame < 5; ++frame) s.step(3);
    }
};

}  // namespace

TEST_CASE("fast Hessian assembly gives the same matrix as the reference assembly") {
    Scene scene;
    const Simulation& sim = scene.sheet.simulation();
    const Eigen::VectorXd x = dofs(sim);

    // Pinned dofs: the outer border of the rectangle (pin_boundary).
    const auto& rest = sim.mesh().rest_positions;
    const Eigen::Vector2d lo = rest.rowwise().minCoeff(), hi = rest.rowwise().maxCoeff();
    std::vector<char> pinned(x.size(), 0);
    for (int v = 0; v < rest.cols(); ++v) {
        const V p = rest.col(v);
        const bool border = std::abs(p.x() - lo.x()) < 1e-9 || std::abs(p.x() - hi.x()) < 1e-9 ||
                            std::abs(p.y() - lo.y()) < 1e-9 || std::abs(p.y() - hi.y()) < 1e-9;
        pinned[2 * v] = pinned[2 * v + 1] = border;
    }

    for (bool project : {false, true}) {
        CAPTURE(project);
        const Eigen::MatrixXd fast = Eigen::MatrixXd(sim.constrained_hessian(x, project));
        Eigen::MatrixXd ref = Eigen::MatrixXd(sim.hessian(x, project, /*include_springs=*/false));
        for (int i = 0; i < ref.rows(); ++i)
            if (pinned[i]) {
                ref.row(i).setZero();
                ref.col(i).setZero();
                ref(i, i) = 1.0;
            }
        const double scale = ref.cwiseAbs().maxCoeff();
        // Same terms summed in a different order: equal to rounding.
        CHECK((fast - ref).cwiseAbs().maxCoeff() <= 1e-12 * scale);
        // Asking twice (pattern and caches warm) gives exactly the same numbers.
        CHECK(Eigen::MatrixXd(sim.constrained_hessian(x, project)) == fast);
    }
}

TEST_CASE("element loops on several cores give bit-identical energy and forces") {
    Scene scene;
    const Simulation& sim = scene.sheet.simulation();
    const Eigen::VectorXd x = dofs(sim);
    const double E = sim.energy(x);
    const Eigen::VectorXd g = sim.gradient(x);
    REQUIRE(std::isfinite(E));
    for (int k = 0; k < 5; ++k) {
        CHECK(sim.energy(x) == E);
        CHECK(sim.gradient(x) == g);
    }
}

TEST_CASE("wrinkling cache: a change of tissue parameters is never served stale") {
    // Two identical sheets: one evaluated with soft skin first (filling its
    // cache), then switched to stiff skin; the other stiff from the start.
    const SheetGeometry geometry{40.0, 30.0, 2.5};
    Sheet warm(geometry), fresh(geometry);
    TissueParams soft = living_skin(), stiff = living_skin();
    stiff.shear_modulus *= 3.0;
    stiff.fibre_stiffness *= 2.0;
    warm.simulation().set_params(soft);
    fresh.simulation().set_params(stiff);

    // A squeezed state, so many elements are wrinkled (where the cache matters).
    Eigen::VectorXd x = dofs(warm.simulation());
    for (int i = 0; i < x.size(); i += 2) x[i] *= 0.9;
    REQUIRE(warm.simulation().mesh().vertex_count() == fresh.simulation().mesh().vertex_count());

    const double E_soft = warm.simulation().energy(x);
    (void)warm.simulation().gradient(x);
    warm.simulation().set_params(stiff);
    CHECK(warm.simulation().energy(x) != E_soft);
    CHECK(warm.simulation().energy(x) == fresh.simulation().energy(x));
    CHECK(warm.simulation().gradient(x) == fresh.simulation().gradient(x));
}
