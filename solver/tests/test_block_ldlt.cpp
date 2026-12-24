// The sparse direct solver (block_ldlt.hpp), against a dense solve, and what
// step() relies on it for: grabs and sutures as extra unknowns.
#include <doctest/doctest.h>

#include <cmath>
#include <vector>

#include <Eigen/Dense>

#include "../src/block_ldlt.hpp"
#include "skinsim/sheet.hpp"

using namespace skinsim;
using V = Eigen::Vector2d;
using Sparse = Eigen::SparseMatrix<double>;

namespace {

// Stiffness of an n x n grid of 2D points joined by springs, plus `shift` on
// the diagonal; bordered with `ties` pairs of extra unknowns, each joined to a
// scattered patch of points and with -1 on its diagonal.
Sparse grid(int n, double shift, int ties) {
    const int N = n * n;
    std::vector<Eigen::Triplet<double>> t;
    const auto block = [&](int a, int b, const Eigen::Matrix2d& K) {
        for (int i = 0; i < 2; ++i)
            for (int j = 0; j < 2; ++j) t.emplace_back(2 * a + i, 2 * b + j, K(i, j));
    };
    const auto spring = [&](int a, int b, V d) {
        const Eigen::Matrix2d K = d * d.transpose() + 0.2 * Eigen::Matrix2d::Identity();
        block(a, a, K);
        block(b, b, K);
        block(a, b, -K);
        block(b, a, -K);
    };
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) {
            const int a = y * n + x;
            block(a, a, shift * Eigen::Matrix2d::Identity());
            if (x + 1 < n) spring(a, a + 1, V(1.0, 0.1 * y / n));
            if (y + 1 < n) spring(a, a + n, V(0.2, 1.0));
            if (x + 1 < n && y + 1 < n) spring(a, a + n + 1, V(0.7, 0.7));
        }
    for (int k = 0; k < ties; ++k) {
        block(N + k, N + k, -Eigen::Matrix2d::Identity());
        for (int i = 0; i < 9; ++i) {
            const int a = (37 * k + 11 * i * i + 5) % N;
            const Eigen::Matrix2d W = (0.3 + 0.1 * i) * Eigen::Matrix2d::Identity();
            block(N + k, a, W);
            block(a, N + k, W);
        }
    }
    Sparse A(2 * (N + ties), 2 * (N + ties));
    A.setFromTriplets(t.begin(), t.end());
    return A;
}

}  // namespace

TEST_CASE("block LDLT: same solution and inertia as dense algebra") {
    WorkerPool pool;
    BlockLdlt ldlt;
    // Positive definite, bordered (quasi-definite), and indefinite; the same
    // object throughout, so that changed patterns are analysed again.
    for (const auto& [n, shift, ties] : {std::tuple{3, 0.1, 0}, {17, 0.1, 0}, {17, 0.1, 12}, {17, 0.4, 12}, {17, -0.37, 3}}) {
        CAPTURE(n);
        CAPTURE(shift);
        CAPTURE(ties);
        const Sparse A = grid(n, shift, ties);
        const Eigen::MatrixXd D(A);
        REQUIRE(ldlt.factorize(A, pool));
        const Eigen::VectorXd b = Eigen::VectorXd::LinSpaced(A.rows(), -1.0, 2.0);
        const Eigen::VectorXd x = ldlt.solve(b);
        CHECK((D * x - b).norm() < 1e-9 * b.norm());
        const Eigen::VectorXd ev = Eigen::SelfAdjointEigenSolver<Eigen::MatrixXd>(D, Eigen::EigenvaluesOnly).eigenvalues();
        CHECK(ldlt.negative_pivots() == (ev.array() < 0.0).count());
    }
}

TEST_CASE("block LDLT refuses a singular matrix") {
    WorkerPool pool;
    BlockLdlt ldlt;
    Sparse A(4, 4);
    for (int i = 0; i < 4; ++i) A.insert(i, i) = i == 2 ? 0.0 : 1.0;
    A.makeCompressed();
    CHECK_FALSE(ldlt.factorize(A, pool));
}

TEST_CASE("many sutures under tension settle in a bounded number of iterations") {
    // Sutures squeeze the tissue between their bites; that tissue is only
    // stable because of the sutures. A solver that judges the skin without
    // them falls back to the slow approximate Hessian for hundreds of
    // iterations.
    Sheet s(SheetGeometry{100.0, 60.0, 2.5});
    Simulation& sim0 = s.simulation();
    sim0.set_rest_tolerance(1e-5);
    REQUIRE(s.settle());
    FlapShape shape;
    REQUIRE(s.make_flap(design_flap(FlapType::Rhomboid, V(-6, 0), V(1, 0), 16.0, shape), 6.0) == 1);
    s.cut_rest({V(-22, -14), V(-16, -20), V(-6, -22)});
    s.cut_rest({V(20, 14), V(26, 8), V(28, 0)});
    REQUIRE(s.settle());
    s.tie_key_sutures(0, 0.0, 0);
    int iterations = 0;
    for (int frame = 0; frame < 200; ++frame) {
        const StepInfo i = s.simulation().step(5);
        iterations += i.iterations;
        if (!s.adapt() && i.converged) break;
    }
    MESSAGE(s.mesh().vertex_count() << " vertices, " << s.simulation().suture_count() << " sutures: " << iterations
                                    << " iterations");
    CHECK(iterations < 400);
    CHECK_FALSE(s.simulation().tangled());
    CHECK(s.mesh().vertex_count() < 3000);
}
