// Position-based dynamics thread. See rope.hpp.
#include "skinsim/rope.hpp"

#include <algorithm>
#include <cmath>
#include <limits>

namespace skinsim {

using Vec3 = Eigen::Vector3d;

namespace {
constexpr double kInfinity = std::numeric_limits<double>::infinity();
}

int Rope::add_particle(const Vec3& p) {
    x_.push_back(p);
    prev_.push_back(p);
    target_.push_back(p);
    pinned_.push_back(0);
    return static_cast<int>(x_.size()) - 1;
}

int Rope::add_segment(int i, int j, double rest_length) {
    segments_.push_back({i, j, std::max(0.0, rest_length)});
    return static_cast<int>(segments_.size()) - 1;
}

void Rope::set_rest_length(int segment, double rest_length) {
    if (std::isfinite(rest_length)) segments_[segment].rest = std::max(0.0, rest_length);
}

void Rope::add_bend(int i, int j, int k) {
    // The bend's two segments (made before it): their lengths set its rest span.
    int a = -1, b = -1;
    for (int s = 0; s < static_cast<int>(segments_.size()); ++s) {
        const Segment& g = segments_[s];
        if ((g.i == i && g.j == j) || (g.i == j && g.j == i)) a = s;
        if ((g.i == j && g.j == k) || (g.i == k && g.j == j)) b = s;
    }
    if (a >= 0 && b >= 0) bends_.push_back({i, k, a, b});
}

void Rope::pin(int i, const Vec3& target) {
    if (!target.allFinite()) return;
    pinned_[i] = 1;
    target_[i] = target;
}

void Rope::unpin(int i) { pinned_[i] = 0; }

void Rope::set_position(int i, const Vec3& p) {
    x_[i] = p;
    prev_[i] = p;
}

void Rope::step(double dt) {
    if (!(dt > 0.0) || !std::isfinite(dt)) return;
    dt = std::min(dt, 0.1);  // a long stall (window dragged...) is not a reason to fling the thread
    const int n = std::max(1, static_cast<int>(std::ceil(dt / params_.max_dt)));
    max_speed_ = 0.0;
    for (int i = 0; i < n; ++i) substep(dt / n);
}

void Rope::substep(double dt) {
    const double r = params_.radius;
    const int np = particle_count();

    // 1. Guess: keep moving as before (less damping), plus gravity. Pinned
    //    particles go straight to their targets. Friction: where the thread
    //    lies on the skin it loses most of its sideways speed, so a dropped
    //    tail stays where it fell. (Only the momentum is damped, not the
    //    constraints' corrections below, which would make the thread stretchy.)
    std::vector<Vec3> p(np);
    for (int i = 0; i < np; ++i) {
        if (pinned_[i]) {
            p[i] = target_[i];
            continue;
        }
        Vec3 v = (x_[i] - prev_[i]) * (1.0 - params_.damping);
        if (x_[i].z() <= r + 1e-6) {
            v.x() *= 1.0 - params_.friction;
            v.y() *= 1.0 - params_.friction;
        }
        p[i] = x_[i] + v + Vec3(0, 0, -params_.gravity * dt * dt);
    }

    // Thread lengths from each pinned particle to every other, along the
    // rope (for the long range attachments below). The rope is a few small
    // trees, so a simple relaxation over the segments finds them quickly.
    std::vector<int> pins;
    for (int i = 0; i < np; ++i)
        if (pinned_[i]) pins.push_back(i);
    std::vector<std::vector<double>> reach(pins.size(), std::vector<double>(np, kInfinity));
    for (size_t k = 0; k < pins.size(); ++k) {
        std::vector<double>& d = reach[k];
        d[pins[k]] = 0.0;
        for (bool changed = true; changed;) {
            changed = false;
            for (const Segment& s : segments_) {
                if (d[s.i] + s.rest < d[s.j]) d[s.j] = d[s.i] + s.rest, changed = true;
                if (d[s.j] + s.rest < d[s.i]) d[s.i] = d[s.j] + s.rest, changed = true;
            }
        }
    }

    // 2. Enforce the constraints, a few rounds over all of them. A pinned
    //    particle has "infinite mass": its partner makes the whole correction.
    const double bend = std::clamp(params_.bending, 0.0, 1.0);
    for (int it = 0; it < params_.iterations; ++it) {
        for (int i = 0; i < np; ++i)
            if (!pinned_[i] && p[i].z() < r) p[i].z() = r;
        // Long range attachments (Kim, Chentanez and Muller, "Long Range
        // Attachments", 2012): no particle may be farther from a pin than the
        // thread between them is long. Segment by segment, the pin's hold
        // takes as many rounds to reach the far end as there are segments, so
        // a hanging thread would sag and stretch; this reaches every particle
        // at once. It only ever pulls in, so slack thread is left alone.
        for (size_t k = 0; k < pins.size(); ++k) {
            const Vec3& anchor = p[pins[k]];
            for (int i = 0; i < np; ++i) {
                if (pinned_[i] || !(reach[k][i] < kInfinity)) continue;
                const Vec3 d = p[i] - anchor;
                const double len = d.norm();
                if (len > reach[k][i] && len > 1e-12) p[i] = anchor + d * (reach[k][i] / len);
            }
        }
        // Gauss-Seidel corrections spread along the chain in the order they
        // are made: sweeping alternately forwards and backwards keeps the
        // leftover error from piling up at one end.
        const int ns = static_cast<int>(segments_.size());
        for (int n = 0; n < ns; ++n) {
            const Segment& s = segments_[(it % 2 == 0) ? n : ns - 1 - n];
            const Vec3 d = p[s.j] - p[s.i];
            const double len = d.norm();
            if (!(len > 1e-12)) continue;
            const double wi = pinned_[s.i] ? 0.0 : 1.0, wj = pinned_[s.j] ? 0.0 : 1.0;
            if (wi + wj == 0.0) continue;
            const Vec3 corr = (len - s.rest) / (len * (wi + wj)) * d;
            p[s.i] += wi * corr;
            p[s.j] -= wj * corr;
        }
        // Bending: a soft distance constraint across each bend (particle i
        // to i + 2), pushing them out to the span they have when straight. It
        // only pushes apart (a bent thread straightens; a straight one is not
        // squeezed), and only by a fraction each round: a springy thread.
        for (const Bend& b : bends_) {
            const Vec3 d = p[b.k] - p[b.i];
            const double len = d.norm();
            const double rest = segments_[b.seg_a].rest + segments_[b.seg_b].rest;
            if (!(len > 1e-12) || len >= rest) continue;
            const double wi = pinned_[b.i] ? 0.0 : 1.0, wk = pinned_[b.k] ? 0.0 : 1.0;
            if (wi + wk == 0.0) continue;
            const Vec3 corr = bend * (len - rest) / (len * (wi + wk)) * d;
            p[b.i] += wi * corr;
            p[b.k] -= wk * corr;
        }
    }
    // The skin: nothing goes below it (also clamped at the start of each
    // round, so the segments get the last word and stay their length).
    for (int i = 0; i < np; ++i)
        if (!pinned_[i] && p[i].z() < r) p[i].z() = r;

    // 3. The movement made is the new velocity. Anything not finite (it should
    //    never happen) puts the particle back where it was.
    for (int i = 0; i < np; ++i) {
        if (!p[i].allFinite()) p[i] = x_[i];
        max_speed_ = std::max(max_speed_, (p[i] - x_[i]).norm() / dt);
        prev_[i] = x_[i];
        x_[i] = p[i];
    }
}

// ---------------------------------------------------------------------------
// SutureThread
// ---------------------------------------------------------------------------

namespace {
constexpr int kLoopASegments = 7;
constexpr int kLoopBSegments = 11;
constexpr int kShortSegments = 6;
constexpr int kLongSegments = 18;

Vec3 on_skin(const Eigen::Vector2d& p) { return Vec3(p.x(), p.y(), 0.0); }
}  // namespace

std::vector<int> SutureThread::make_strand(const Vec3& from, const Vec3& to, int segments) {
    std::vector<int> strand{knot_};
    std::vector<int> segs;
    const double piece = (to - from).norm() / segments;
    for (int i = 1; i <= segments; ++i) {
        strand.push_back(rope_.add_particle(from + (to - from) * (static_cast<double>(i) / segments)));
        segs.push_back(rope_.add_segment(strand[i - 1], strand[i], piece));
        if (i >= 2) rope_.add_bend(strand[i - 2], strand[i - 1], strand[i]);
    }
    segments_of_.push_back(segs);
    return strand;
}

SutureThread::SutureThread(const Input& in, const RopeParams& params) : rope_(params) {
    const Eigen::Vector2d ab = in.hole_b - in.hole_a;
    const double span = std::max(ab.norm(), 1e-3);
    const Eigen::Vector2d along = ab / span;
    const Eigen::Vector2d across(-along.y(), along.x());
    // Start with the knot just above the skin between the holes, the loops
    // straight to the holes and the tails laid out to either side: the first
    // few frames drop it all into place.
    const Eigen::Vector2d k2 = in.hole_a + kKnotAt * ab;
    const Vec3 k(k2.x(), k2.y(), 1.0);
    knot_ = rope_.add_particle(k);
    loop_a_ = make_strand(k, on_skin(in.hole_a), kLoopASegments);
    loop_b_ = make_strand(k, on_skin(in.hole_b), kLoopBSegments);
    const Eigen::Vector2d s_end = k2 - along * 0.6 * kShortTail + across * 0.8 * kShortTail;
    short_ = make_strand(k, Vec3(s_end.x(), s_end.y(), 0.5), kShortSegments);
    long_ = make_strand(k, on_skin(in.hole_b), kLongSegments);
    // The long tail bows out to the side the short one is not on, clear of the loop.
    for (int i = 1; i < kLongSegments; ++i) {
        const double bow = 0.35 * kLongTail * std::sin(3.14159265358979 * i / kLongSegments);
        const Vec3 p = rope_.position(long_[i]);
        rope_.set_position(long_[i], Vec3(p.x() - bow * across.x(), p.y() - bow * across.y(), p.z()));
    }
    update(in, 0.0);
}

double SutureThread::long_tail_length() const {
    double sum = 0.0;
    for (int s : segments_of_[3]) sum += rope_.rest_length(s);
    return sum;
}

void SutureThread::update(const Input& in, double dt) {
    // The loop: the holes are where the skin has them now.
    rope_.pin(loop_a_.back(), on_skin(in.hole_a));
    rope_.pin(loop_b_.back(), on_skin(in.hole_b));
    const double span = (in.hole_b - in.hole_a).norm();
    const double loop = span + kSlackShown * std::max(0.0, in.slack);
    const bool locked = in.locked;
    const bool held = in.held && in.hold.allFinite();
    // The tails are cut when the knot is locked; a locked knot taken hold of
    // again (to pull it tighter) has its ear drawn out to the finger, and
    // trimmed back when let go.
    if (locked && !held && (!was_locked_ || was_held_)) {
        // What is left of each tail sticks out of the knot, across the stitch
        // and leaning a little along it: clear of the loop, and the same on
        // every stitch whichever way its thread was pulled.
        const Eigen::Vector2d along =
            span > 1e-9 ? Eigen::Vector2d((in.hole_b - in.hole_a) / span) : Eigen::Vector2d(1, 0);
        const Eigen::Vector2d ear = 0.5 * along - 0.866 * Eigen::Vector2d(-along.y(), along.x());
        const Vec3 k = rope_.position(knot_);
        for (const std::vector<int>* tail : {&short_, &long_}) {
            const double side = tail == &long_ ? 1.0 : -1.0;
            const Vec3 dir(side * ear.x(), side * ear.y(), 0.0);
            const int n = static_cast<int>(tail->size()) - 1;
            for (int i = 1; i <= n; ++i) rope_.set_position((*tail)[i], k + dir * (kEar * i / n));
        }
    }
    was_locked_ = locked;
    // Loose, the long tail reaches from the knot to the exit hole however wide the bite.
    const double loose_tail =
        std::max(std::min(kMaxLongTail, kLongTail + 2.0 * std::max(0.0, in.slid)), (1.0 - kKnotAt) * loop);
    const double lengths[4] = {
        kKnotAt * loop,
        (1.0 - kKnotAt) * loop,
        locked ? kEar : kShortTail,
        locked ? kEar : loose_tail,
    };
    // Held by the finger, the long tail runs straight from the knot to it:
    // a pulled thread is taut (where the finger is nearer, it is thread
    // gathered in the hand).
    double held_tail = -1.0;
    if (held) held_tail = std::max(kEar, (in.hold - knot()).norm());
    for (int s = 0; s < 4; ++s) {
        const double length = (s == 3 && held_tail > 0.0) ? held_tail : lengths[s];
        const double piece = length / static_cast<double>(segments_of_[s].size());
        for (int seg : segments_of_[s]) rope_.set_rest_length(seg, piece);
    }

    // The long tail's end goes where the finger is; let go, it lies at the
    // exit hole until the knot is tied.
    if (held) {
        rope_.pin(long_.back(), in.hold);
    } else if (!locked) {
        rope_.pin(long_.back(), on_skin(in.hole_b));
    } else if (was_held_ || rope_.pinned(long_.back())) {
        rope_.unpin(long_.back());
    }
    was_held_ = held;
    // Trimmed ears are short and stiff: they stick out of the knot.
    rope_.params().bending = locked && !held ? 0.8 : RopeParams{}.bending;
    rope_.step(dt);
}

std::vector<Vec3> SutureThread::joined(const std::vector<int>& first, const std::vector<int>& second) const {
    // first reversed (its far end ... knot), then second (knot ... its far end).
    std::vector<Vec3> out;
    for (auto it = first.rbegin(); it != first.rend(); ++it) out.push_back(rope_.position(*it));
    for (size_t i = 1; i < second.size(); ++i) out.push_back(rope_.position(second[i]));
    return out;
}

std::vector<Vec3> SutureThread::loop() const { return joined(loop_a_, loop_b_); }
std::vector<Vec3> SutureThread::tails() const { return joined(short_, long_); }

}  // namespace skinsim
