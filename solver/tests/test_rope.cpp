// Tests for the drawn thread (rope.hpp): a position-based dynamics rope, and
// a stitch's thread laid out round its knot.

#include <doctest/doctest.h>

#include <cmath>

#include "skinsim/rope.hpp"

using namespace skinsim;

namespace {

using V3 = Eigen::Vector3d;
using V = Eigen::Vector2d;

// A straight chain of n segments, each `piece` mm, from `start` along x.
Rope chain(int n, double piece, const V3& start) {
    Rope r;
    for (int i = 0; i <= n; ++i) r.add_particle(start + V3(i * piece, 0, 0));
    for (int i = 0; i < n; ++i) r.add_segment(i, i + 1, piece);
    for (int i = 0; i + 2 <= n; ++i) r.add_bend(i, i + 1, i + 2);
    return r;
}

double segment_error(const Rope& r, int n, double piece) {
    double worst = 0.0;
    for (int i = 0; i < n; ++i)
        worst = std::max(worst, std::abs((r.position(i + 1) - r.position(i)).norm() - piece) / piece);
    return worst;
}

}  // namespace

TEST_CASE("rope: a chain pinned in the air drapes onto the skin and keeps its length") {
    const int n = 20;
    Rope r = chain(n, 1.0, V3(0, 0, 8));
    r.pin(0, V3(0, 0, 8));
    for (int f = 0; f < 600; ++f) r.step(1.0 / 60.0);
    CHECK(r.position(0).isApprox(V3(0, 0, 8)));  // the pin holds
    for (int i = 0; i < r.particle_count(); ++i) CHECK(r.position(i).z() >= r.params().radius - 1e-9);
    CHECK(r.position(n).z() < 0.5);              // the free end lies on the skin
    // Nearly inextensible: the worst is the corner where it touches down
    // (the skin pushes that particle up, its segment then pulls it back).
    CHECK(segment_error(r, n, 1.0) < 0.05);
    CHECK(r.max_speed() < 1.0);                  // and it has settled (mm/s)
}

TEST_CASE("rope: changed rest lengths are followed; a far pin stretches it without blowing up") {
    // Thread drawn through the knot makes the tail longer a little at a time.
    // (A real thread is never perfectly straight: a slight zigzag.)
    const int n = 10;
    Rope r = chain(n, 1.0, V3(0, 0, 0.15));
    for (int i = 1; i <= n; i += 2) r.set_position(i, r.position(i) + V3(0, 0.1, 0));
    r.pin(0, V3(0, 0, 0.15));
    for (int f = 0; f < 600; ++f) {
        for (int i = 0; i < n; ++i) r.set_rest_length(i, 1.0 + std::min(1.0, f / 200.0));
        r.step(1.0 / 60.0);
    }
    CHECK(segment_error(r, n, 2.0) < 0.03);

    r.pin(n, V3(1e4, -1e4, 50));  // the finger far off the screen
    for (int f = 0; f < 120; ++f) r.step(1.0 / 60.0);
    for (int i = 0; i < r.particle_count(); ++i) CHECK(r.position(i).allFinite());
    r.step(10.0);  // a long stall is taken in bounded steps
    for (int i = 0; i < r.particle_count(); ++i) CHECK(r.position(i).allFinite());
}

TEST_CASE("suture thread: a taut loop runs straight through the knot between the holes") {
    SutureThread::Input in;
    in.hole_a = V(-3, 0);
    in.hole_b = V(4, 1);
    in.slack = 0.0;
    SutureThread t(in);
    for (int f = 0; f < 400; ++f) t.update(in, 1.0 / 60.0);
    const V3 k = t.knot();
    const V ab = in.hole_b - in.hole_a;
    const V rel = V(k.x(), k.y()) - in.hole_a;
    const double off_line = std::abs(ab.x() * rel.y() - ab.y() * rel.x()) / ab.norm();
    CHECK(off_line < 0.4);
    CHECK(rel.dot(ab) / ab.squaredNorm() == doctest::Approx(SutureThread::kKnotAt).epsilon(0.15));
    CHECK(k.z() < 1.0);
    const std::vector<V3> loop = t.loop();
    CHECK(V(loop.front().x(), loop.front().y()).isApprox(in.hole_a));
    CHECK(V(loop.back().x(), loop.back().y()).isApprox(in.hole_b));
}

TEST_CASE("suture thread: thread drawn through the knot lengthens the long tail; locking trims the tails") {
    SutureThread::Input in;
    in.hole_a = V(-3, 0);
    in.hole_b = V(3, 0);
    in.slack = 2.0;
    SutureThread t(in);
    const double tail0 = t.long_tail_length();
    CHECK(tail0 == doctest::Approx(SutureThread::kLongTail));

    // The finger lifts the tail's end and pulls: the end follows the finger.
    in.slack = 0.0;
    in.slid = 3.0;
    in.held = true;
    in.hold = V3(20, -15, 6);
    for (int f = 0; f < 120; ++f) t.update(in, 1.0 / 60.0);
    CHECK(t.tail_end().isApprox(in.hold));
    // Held, the tail runs straight from the knot to the finger.
    CHECK(t.long_tail_length() == doctest::Approx((in.hold - t.knot()).norm()).epsilon(0.01));

    // Let go: its end lies at the exit hole, where the next press finds it, as long as the thread drawn through
    // made it (twice the loop's shortening: the loop crosses the wound twice).
    in.held = false;
    for (int f = 0; f < 300; ++f) t.update(in, 1.0 / 60.0);
    CHECK(t.long_tail_length() == doctest::Approx(tail0 + 6.0));
    CHECK(V(t.tail_end().x(), t.tail_end().y()).isApprox(in.hole_b));
    CHECK(t.tail_end().z() < 0.5);

    in.locked = true;
    for (int f = 0; f < 60; ++f) t.update(in, 1.0 / 60.0);
    CHECK(t.long_tail_length() == doctest::Approx(SutureThread::kEar));
    for (const V3& p : t.tails()) CHECK((p - t.knot()).norm() < SutureThread::kEar + 0.5);
    // A square knot's ears: beside their own strands, both on one side of the stitch (along x).
    CHECK(t.tails().front().y() > t.knot().y() + 0.5);
    CHECK(t.tails().back().y() > t.knot().y() + 0.5);
    CHECK(t.tails().front().x() < t.knot().x() - 0.5);
    CHECK(t.tails().back().x() > t.knot().x() + 0.5);

    // A locked knot taken hold of again (to pull it tighter): the ear is
    // drawn out to the finger, and trimmed back when let go.
    in.held = true;
    in.hold = V3(15, -10, 5);
    for (int f = 0; f < 120; ++f) t.update(in, 1.0 / 60.0);
    CHECK(t.tail_end().isApprox(in.hold));
    CHECK(t.long_tail_length() == doctest::Approx((in.hold - t.knot()).norm()).epsilon(0.01));
    in.held = false;
    for (int f = 0; f < 60; ++f) t.update(in, 1.0 / 60.0);
    CHECK(t.long_tail_length() == doctest::Approx(SutureThread::kEar));
    for (const V3& p : t.tails()) CHECK((p - t.knot()).norm() < SutureThread::kEar + 0.5);
    for (const V3& p : t.tails()) CHECK(p.allFinite());
}
