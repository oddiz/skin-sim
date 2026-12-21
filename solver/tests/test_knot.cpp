// Tests for stitching by hand (M11): a stitch laid with a loose first throw,
// pulled tight by the hand (the thread sliding through the knot, which holds
// when the hand lets go: a ratchet), and locked with two more throws.

#include <doctest/doctest.h>

#include <cmath>
#include <random>
#include <string>

#include "skinsim/sheet.hpp"

using namespace skinsim;

namespace {

using V = Eigen::Vector2d;

const SheetGeometry kGeometry{100.0, 60.0, 2.5};

void settle(Simulation& sim) {
    for (int frame = 0; frame < 300; ++frame)
        if (sim.step(20).converged) return;
}

MaterialPoint at(const Simulation& sim, const V& p) {
    MaterialPoint m;
    REQUIRE(sim.material_point_at(p, m));
    return m;
}

// A vertical incision whose right lip is pulled 7 mm away by forceps and held
// there, so closing it takes a few newtons.
Sheet held_open_wound() {
    Sheet s(kGeometry);
    REQUIRE(s.cut_rest({V(0, -15), V(0, 15)}) > 0);
    Simulation& sim = s.simulation();
    REQUIRE(sim.grab(0, V(4, 0)));
    sim.move_grab(0, V(11, 0));
    settle(sim);
    return s;
}

// A loose stitch across the held-open wound at height y: 3 mm bites.
int stitch_across(Simulation& sim, double y, int thread = 0) {
    MaterialPoint lip, other;
    REQUIRE(sim.nearest_lip_point(V(0, y), 8.0, lip));
    REQUIRE(sim.opposite_lip_point(lip, other));
    const V left = sim.position_of(lip) - V(3, 0);
    const V right = sim.position_of(other) + V(3, 0);
    return sim.add_loose_suture(at(sim, left), at(sim, right), thread);
}

SutureInfo info_of(const Simulation& sim, int id) {
    for (const SutureInfo& i : sim.suture_info())
        if (i.id == id) return i;
    FAIL("no such suture");
    return {};
}

}  // namespace

TEST_CASE("pulled thread: gradient and Hessian match finite differences in every branch") {
    // slack: a loose throw, not pulled. pull: pulled, the knot sliding (the
    // spring part inactive). spring: tied short and pulled, so the stretched
    // spring pulls harder than the hand.
    for (const char* branch : {"slack", "pull", "spring"}) {
        CAPTURE(branch);
        Sheet s(kGeometry);
        REQUIRE(s.cut_rest({V(-15, 0), V(15, 0)}) > 0);
        Simulation& sim = s.simulation();
        TissueParams p;
        p.pin_boundary = false;
        sim.set_params(p);
        SutureParams sp;
        sp.stiffness = 3.0;  // moderate, so finite differences are well conditioned
        sim.set_suture_params(sp);
        const int id = sim.add_loose_suture(at(sim, V(-2.3, 3.1)), at(sim, V(1.7, -2.9)));
        REQUIRE(id > 0);
        if (std::string(branch) == "spring") REQUIRE(sim.set_suture_tightness(id, 0.9));
        if (std::string(branch) != "slack") REQUIRE(sim.set_suture_pull(id, 0.4));

        std::mt19937 rng(7);
        std::uniform_real_distribution<double> noise(-0.2, 0.2);
        Eigen::VectorXd x = sim.dofs();
        for (int i = 0; i < x.size(); ++i) x[i] += noise(rng);

        const Eigen::VectorXd g = sim.gradient(x);
        const Eigen::MatrixXd H = Eigen::MatrixXd(sim.hessian(x, false));
        const double h = 1e-6;
        int checked = 0;
        for (int i = 0; i < x.size(); ++i) {
            if (sim.mesh().rest_positions.col(i / 2).norm() > 6.0) continue;
            Eigen::VectorXd xp = x, xm = x;
            xp[i] += h;
            xm[i] -= h;
            CHECK(g[i] == doctest::Approx((sim.energy(xp) - sim.energy(xm)) / (2 * h)).epsilon(1e-5).scale(1e-3));
            const Eigen::VectorXd col = (sim.gradient(xp) - sim.gradient(xm)) / (2 * h);
            CHECK((H.col(i) - col).norm() < 1e-5 * (1.0 + col.norm()));
            ++checked;
        }
        CHECK(checked > 20);
    }
}

TEST_CASE("a loose first throw pulls on nothing") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    const int id = stitch_across(sim, 0.0);
    REQUIRE(id > 0);
    settle(sim);
    const SutureInfo i = info_of(sim, id);
    CHECK(i.force == 0.0);
    CHECK(i.slack > 1.0);
    CHECK(i.throws == 1);
    CHECK(i.lip_gap > 5.0);  // the wound is still held 7 mm open
}

TEST_CASE("pulling the thread closes the wound with the hand's tension; letting go keeps it") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    const int id = stitch_across(sim, 0.0);
    REQUIRE(id > 0);
    settle(sim);
    const double gap0 = info_of(sim, id).lip_gap;

    // Pull with 0.6 N: the thread slides through the knot until the skin
    // resists as hard. At rest, the tension in the thread is the pull.
    REQUIRE(sim.set_suture_pull(id, 0.6));
    const double L_grab = info_of(sim, id).rest_length;
    settle(sim);
    CHECK(info_of(sim, id).rest_length == L_grab);  // held: the knot takes nothing up yet
    REQUIRE(sim.release_suture_pull(id));             // let go: it holds what the pull gained
    REQUIRE(sim.set_suture_pull(id, 0.6));            // and take hold again
    settle(sim);
    SutureInfo i = info_of(sim, id);
    MESSAGE("gap " << gap0 << " mm -> " << i.lip_gap << " mm at 0.6 N; thread drawn through " << i.slid << " mm");
    CHECK(i.tension == doctest::Approx(0.6).epsilon(0.01));
    CHECK(i.force == doctest::Approx(1.2).epsilon(0.01));  // the loop crosses the wound twice
    CHECK(i.lip_gap < gap0 - 1.0);
    CHECK(i.slack == doctest::Approx(0.0).scale(1e-6));
    CHECK(i.slid > 1.0);

    // Pull harder: the edges come (or are squeezed) together harder.
    REQUIRE(sim.set_suture_pull(id, 2.0));
    settle(sim);
    const double gap_hard = info_of(sim, id).lip_gap;
    MESSAGE("at 2 N: gap " << gap_hard << " mm, loop stress " << 1000 * info_of(sim, id).loop_stress << " kPa (was "
                           << 1000 * i.loop_stress << ")");
    CHECK(gap_hard <= i.lip_gap + 0.02);
    CHECK(info_of(sim, id).loop_stress < i.loop_stress);

    // Let go: the knot holds. The tension stays where the pull left it.
    REQUIRE(sim.release_suture_pull(id));
    settle(sim);
    i = info_of(sim, id);
    CHECK(i.pull == 0.0);
    CHECK(i.tension == doctest::Approx(2.0).epsilon(0.02));
    CHECK(i.lip_gap == doctest::Approx(gap_hard).epsilon(0.02).scale(0.05));

    // A new grab: a gentler pull does nothing, the knot will not slide back.
    const double L = i.rest_length;
    REQUIRE(sim.set_suture_pull(id, 0.5));
    settle(sim);
    CHECK(info_of(sim, id).rest_length == doctest::Approx(L));
    CHECK(info_of(sim, id).tension == doctest::Approx(2.0).epsilon(0.02));
    CHECK(sim.min_area_ratio() > 0.0);
}

TEST_CASE("while held, the tension follows the hand both ways, down to what the knot held") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    const int id = stitch_across(sim, 0.0);
    settle(sim);
    const double gap0 = info_of(sim, id).lip_gap;

    // First grab, from the loose throw: pull, then ease right off: the wound
    // opens again (nothing is kept until the hand lets go).
    REQUIRE(sim.set_suture_pull(id, 1.0));
    settle(sim);
    CHECK(info_of(sim, id).lip_gap < gap0 - 1.0);
    CHECK(info_of(sim, id).slack == 0.0);  // a pulled thread is taut
    REQUIRE(sim.set_suture_pull(id, 0.2));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(0.2).epsilon(0.02));
    REQUIRE(sim.set_suture_pull(id, 0.8));
    settle(sim);
    REQUIRE(sim.release_suture_pull(id));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(0.8).epsilon(0.02));

    // Second grab: easing off cannot go below the 0.8 N the knot holds...
    REQUIRE(sim.set_suture_pull(id, 0.3));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(0.8).epsilon(0.02));
    // ...but once pulled tighter, it eases back down to it.
    REQUIRE(sim.set_suture_pull(id, 1.5));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(1.5).epsilon(0.02));
    REQUIRE(sim.set_suture_pull(id, 0.0));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(0.8).epsilon(0.02));
    REQUIRE(sim.release_suture_pull(id));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(0.8).epsilon(0.02));
}

TEST_CASE("drawing thread through the knot closes the gap as fast as the hand moves (1:1)") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    const int id = stitch_across(sim, 0.0);
    settle(sim);
    const SutureInfo i0 = info_of(sim, id);
    REQUIRE(i0.slack > 0.5);
    const double take_up = i0.slack;  // thread it takes to make the loop taut

    // Taking up the slack: no tension, the gap stays.
    REQUIRE(sim.set_suture_drawn(id, take_up - 0.2));
    settle(sim);
    CHECK(info_of(sim, id).tension < 1e-6);
    CHECK(info_of(sim, id).lip_gap == doctest::Approx(i0.lip_gap).epsilon(0.02));

    // Then every mm of thread closes the gap by about 1 mm.
    double last_gap = i0.lip_gap;
    for (double extra = 1.0; extra <= 6.0; extra += 0.5) {
        REQUIRE(sim.set_suture_drawn(id, take_up + extra));
        settle(sim);
        const SutureInfo i = info_of(sim, id);
        MESSAGE("drawn " << take_up + extra << " mm: gap " << i.lip_gap << " mm, tension " << i.tension << " N");
        if (last_gap > 0.6) CHECK(last_gap - i.lip_gap == doctest::Approx(0.5).epsilon(0.3));
        last_gap = i.lip_gap;
    }
    CHECK(last_gap < 0.2);

    // Giving thread back opens it again, but not past where the grab began.
    REQUIRE(sim.set_suture_drawn(id, 0.0));
    settle(sim);
    CHECK(info_of(sim, id).lip_gap == doctest::Approx(i0.lip_gap).epsilon(0.02));
    CHECK(info_of(sim, id).rest_length == doctest::Approx(i0.rest_length));

    // Let go tight; the next grab cannot loosen it.
    REQUIRE(sim.set_suture_drawn(id, take_up + 6.0));
    settle(sim);
    const double tied = info_of(sim, id).tension;
    REQUIRE(sim.release_suture_pull(id));
    REQUIRE(sim.set_suture_drawn(id, 0.0));
    settle(sim);
    CHECK(info_of(sim, id).tension == doctest::Approx(tied).epsilon(0.02));
    REQUIRE(sim.release_suture_pull(id));
}

TEST_CASE("throws: alternating sides make a square knot, the same side a granny; lock_suture lays them square") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    const int id = stitch_across(sim, 0.0);
    REQUIRE(sim.set_suture_pull(id, 1.0));
    settle(sim);

    CHECK(sim.add_suture_throw(id, -1) == 0);  // the first throw went to +1: square so far
    CHECK(info_of(sim, id).pull == 0.0);       // laying a throw ends the pull...
    CHECK(info_of(sim, id).tension == doctest::Approx(1.0).epsilon(0.02));  // ...and keeps the tension
    CHECK(sim.add_suture_throw(id, -1) == 1);   // same side again: granny
    SutureInfo i = info_of(sim, id);
    CHECK(i.throws == 3);
    CHECK_FALSE(i.square);
    CHECK(sim.add_suture_throw(id, +1) == -1);  // three is all

    // Undo the granny throw and lay it the right way.
    CHECK(sim.remove_suture_throw(id));
    CHECK(info_of(sim, id).throws == 2);
    CHECK(info_of(sim, id).square);
    CHECK(sim.add_suture_throw(id, +1) == 0);
    CHECK(info_of(sim, id).square);
    CHECK(sim.remove_suture_throw(id));
    CHECK(sim.remove_suture_throw(id));
    CHECK_FALSE(sim.remove_suture_throw(id));  // the first throw stays
    CHECK(sim.set_suture_pull(id, 1.5));       // and can be pulled again

    // Locking in one go: the pull is let go (kept) and the knot squared.
    settle(sim);
    REQUIRE(sim.lock_suture(id));
    SutureInfo l = info_of(sim, id);
    CHECK(l.throws == 3);
    CHECK(l.square);
    CHECK(l.pull == 0.0);
    CHECK(l.tension == doctest::Approx(1.5).epsilon(0.02));

    // A suture tied by script is a finished knot (which can be pulled tighter).
    const int tied = sim.add_suture(at(sim, V(-3, 6)), at(sim, V(10, 6)));
    REQUIRE(tied > 0);
    CHECK(info_of(sim, tied).throws == 3);
    CHECK(info_of(sim, tied).square);
    CHECK(sim.set_suture_pull(tied, 1.0));
}

TEST_CASE("pulling harder than the thread holds snaps it at once (if snapping is on)") {
    for (bool can_break : {false, true}) {
        CAPTURE(can_break);
        Sheet s = held_open_wound();
        Simulation& sim = s.simulation();
        SutureParams sp = sim.suture_params();
        sp.can_break = can_break;
        sim.set_suture_params(sp);
        const int id = stitch_across(sim, 0.0, 6);  // 6-0: 1.96 N
        REQUIRE(sim.set_suture_pull(id, 1.5));     // below its strength: fine
        CHECK(sim.suture_count() == 1);
        REQUIRE(sim.set_suture_pull(id, 2.5));
        CHECK(sim.suture_count() == (can_break ? 0 : 1));
        const std::vector<SutureBreak> breaks = sim.take_suture_breaks();
        CHECK(breaks.size() == (can_break ? 1u : 0u));
        if (can_break) CHECK(breaks.at(0).tension == doctest::Approx(2.5));
    }
}

TEST_CASE("a pulled stitch keeps its tension, throws and knot across re-meshing") {
    Sheet s = held_open_wound();
    const int id = stitch_across(s.simulation(), 2.0);
    REQUIRE(s.simulation().set_suture_pull(id, 1.0));
    settle(s.simulation());
    REQUIRE(s.simulation().release_suture_pull(id));
    REQUIRE(s.simulation().add_suture_throw(id, -1) == 0);
    settle(s.simulation());
    const SutureInfo before = info_of(s.simulation(), id);

    REQUIRE(s.cut_rest({V(35, -10), V(35, 10)}) > 0);  // somewhere else: re-meshes everything
    settle(s.simulation());
    const SutureInfo after = info_of(s.simulation(), id);
    CHECK(after.throws == 2);
    CHECK(after.square);
    CHECK(after.tightness == doctest::Approx(before.tightness));
    CHECK(after.slid == doctest::Approx(before.slid));
    MESSAGE("tension " << before.tension << " N -> " << after.tension << " N after re-meshing");
    CHECK(after.tension == doctest::Approx(before.tension).epsilon(0.1));
}

TEST_CASE("a finished knot can be undone back to a loose first throw") {
    Sheet s = held_open_wound();
    Simulation& sim = s.simulation();
    MaterialPoint lip, other;
    REQUIRE(sim.nearest_lip_point(V(0, 0), 8.0, lip));
    REQUIRE(sim.opposite_lip_point(lip, other));
    const int id = sim.add_suture(at(sim, sim.position_of(lip) - V(3, 0)), at(sim, sim.position_of(other) + V(3, 0)));
    settle(sim);
    CHECK(info_of(sim, id).force > 0.5);
    const double tied = info_of(sim, id).force;
    REQUIRE(sim.make_suture_loose(id));
    CHECK(info_of(sim, id).force == 0.0);
    CHECK(info_of(sim, id).throws == 1);
    CHECK(info_of(sim, id).slack > 0.5);
    // Let the wound spring open: it takes up the slack, and the loose loop
    // then holds it less tightly than the knot did.
    settle(sim);
    CHECK(info_of(sim, id).force < tied);
}
