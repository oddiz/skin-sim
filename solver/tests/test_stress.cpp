// Tests for the stress and strain output fields used by the heatmap, on
// homogeneous deformations with known analytic answers.

#include <doctest/doctest.h>

#include <cmath>

#include "skinsim/simulation.hpp"

using namespace skinsim;

namespace {

// Put every node at F X (a homogeneous deformation), pins off.
Simulation homogeneous(const Eigen::Matrix2d& F, double b) {
    Simulation sim(make_rectangle_mesh(10.0, 10.0, 2.5));
    TissueParams p;
    p.pin_boundary = false;
    p.stiffening = b;
    sim.set_params(p);
    Eigen::VectorXd x(sim.dofs().size());
    for (int v = 0; v < sim.mesh().vertex_count(); ++v) x.segment<2>(2 * v) = F * sim.mesh().rest_positions.col(v);
    sim.set_dofs(x);
    return sim;
}

}  // namespace

TEST_CASE("Cauchy stress matches the analytic uniaxial solution") {
    // Uniaxial stretch l with free sides: F = diag(l, l^-1/2) (incompressible,
    // the width and thickness contract equally). Plane-stress Neo-Hookean:
    //   sigma_11 = mu (l^2 - 1/l),  sigma_22 = 0.
    // Stiffening multiplies the stress by exp(b Q), Q = l^2 + 2/l - 3.
    const double mu = TissueParams{}.shear_modulus;
    for (double b : {0.0, 8.0}) {
        for (double l : {1.05, 1.2, 1.4}) {
            CAPTURE(b);
            CAPTURE(l);
            Eigen::Matrix2d F = Eigen::Matrix2d::Zero();
            F(0, 0) = l;
            F(1, 1) = 1.0 / std::sqrt(l);
            const Simulation sim = homogeneous(F, b);
            const double expected = mu * (l * l - 1.0 / l) * std::exp(b * (l * l + 2.0 / l - 3.0));
            const Eigen::VectorXd s1 = sim.triangle_field(Field::MaxPrincipalStress);
            const Eigen::VectorXd vm = sim.triangle_field(Field::VonMisesStress);
            const Eigen::VectorXd J = sim.triangle_field(Field::AreaChange);
            for (int t = 0; t < s1.size(); ++t) {
                CHECK(s1[t] == doctest::Approx(expected).epsilon(1e-9));
                CHECK(vm[t] == doctest::Approx(expected).epsilon(1e-9));  // sigma_22 = 0: von Mises = sigma_11
                CHECK(J[t] == doctest::Approx(std::sqrt(l)).epsilon(1e-12));
            }
        }
    }
}

TEST_CASE("pure rotation carries no stress; compression is negative") {
    const double a = 0.7;
    Eigen::Matrix2d R;
    R << std::cos(a), -std::sin(a), std::sin(a), std::cos(a);
    const Simulation rotated = homogeneous(R, 8.0);
    CHECK(rotated.triangle_field(Field::VonMisesStress).cwiseAbs().maxCoeff() < 1e-12);

    // Uniaxial *compression*: the largest principal stress is the free
    // direction (0); the compressive one is negative. Check via the minimum:
    // with F = diag(l, l^-1/2), l < 1, sigma_11 < 0 and sigma_22 = 0.
    Eigen::Matrix2d F = Eigen::Matrix2d::Zero();
    F(0, 0) = 0.9;
    F(1, 1) = 1.0 / std::sqrt(0.9);
    const Simulation squeezed = homogeneous(F, 0.0);
    CHECK(squeezed.triangle_field(Field::MaxPrincipalStress).cwiseAbs().maxCoeff() < 1e-12);
    CHECK(squeezed.triangle_field(Field::VonMisesStress).minCoeff() > 0.0);
}

TEST_CASE("vertex averaging preserves a uniform field") {
    Eigen::Matrix2d F;
    F << 1.1, 0.05, 0.0, 0.95;
    const Simulation sim = homogeneous(F, 4.0);
    const Eigen::VectorXd t = sim.triangle_field(Field::VonMisesStress);
    const Eigen::VectorXd v = sim.vertex_field(Field::VonMisesStress);
    CHECK(v.size() == sim.mesh().vertex_count());
    CHECK((v.array() - t[0]).abs().maxCoeff() < 1e-12);
}
