#include "block_ldlt.hpp"

#include <algorithm>
#include <cmath>

#include <Eigen/OrderingMethods>

namespace skinsim {

namespace {

constexpr int kPanel = 16;    // columns eliminated before updating the rest of a panel
constexpr int kStrip = 64;    // columns of an update computed as one job
constexpr double kPadding = 0.25;  // explicit zeros accepted when merging supernodes

using Blocks = std::vector<std::vector<int>>;

// Elimination tree (Liu): parent of each column in L. `upper[j]`: rows i < j.
std::vector<int> elimination_tree(const Blocks& upper) {
    const int n = static_cast<int>(upper.size());
    std::vector<int> parent(n, -1), ancestor(n, -1);
    for (int j = 0; j < n; ++j)
        for (int i : upper[j])
            while (i != -1 && i < j) {
                const int next = ancestor[i];
                ancestor[i] = j;
                if (next == -1) parent[i] = j;
                i = next;
            }
    return parent;
}

}  // namespace

void BlockLdlt::analyse(const Matrix& A) {
    n_ = static_cast<int>(A.cols()) / 2;
    const int* outer = A.outerIndexPtr();
    const int* inner = A.innerIndexPtr();

    // Which blocks touch which.
    Blocks touch(n_);
    for (int j = 0; j < A.cols(); ++j)
        for (int k = outer[j]; k < outer[j + 1]; ++k)
            if (inner[k] / 2 > j / 2) {
                touch[j / 2].push_back(inner[k] / 2);
                touch[inner[k] / 2].push_back(j / 2);
            }
    std::vector<Eigen::Triplet<double>> trip;
    for (int j = 0; j < n_; ++j) {
        std::sort(touch[j].begin(), touch[j].end());
        touch[j].erase(std::unique(touch[j].begin(), touch[j].end()), touch[j].end());
        trip.emplace_back(j, j, 1.0);
        for (int i : touch[j]) trip.emplace_back(i, j, 1.0);
    }

    // Fill-reducing order (approximate minimum degree) on the blocks.
    Matrix graph(n_, n_);
    graph.setFromTriplets(trip.begin(), trip.end());
    Eigen::AMDOrdering<int>::PermutationType amd;
    Eigen::AMDOrdering<int>()(graph, amd);
    std::vector<int> order(amd.indices().data(), amd.indices().data() + n_);

    auto upper_pattern = [&](const std::vector<int>& ord) {
        position_.assign(n_, 0);
        for (int k = 0; k < n_; ++k) position_[ord[k]] = k;
        Blocks upper(n_);
        for (int k = 0; k < n_; ++k)
            for (int b : touch[ord[k]])
                if (position_[b] < k) upper[k].push_back(position_[b]);
        return upper;
    };

    // Postorder: children right before their parent, so that columns that can
    // share a supernode are neighbours. It does not change the fill.
    std::vector<int> parent = elimination_tree(upper_pattern(order));
    {
        Blocks children(n_);
        std::vector<int> roots;
        for (int j = 0; j < n_; ++j) (parent[j] < 0 ? roots : children[parent[j]]).push_back(j);
        std::vector<int> post, stack(roots.rbegin(), roots.rend());
        std::vector<size_t> next(n_, 0);
        while (!stack.empty()) {
            const int j = stack.back();
            if (next[j] < children[j].size()) {
                stack.push_back(children[j][next[j]++]);
            } else {
                post.push_back(order[j]);
                stack.pop_back();
            }
        }
        order = std::move(post);
    }
    const Blocks upper = upper_pattern(order);
    parent = elimination_tree(upper);

    // Pattern of L, column by column: A's own entries and the children's.
    Blocks lower(n_), below(n_), children(n_);
    for (int j = 0; j < n_; ++j) {
        for (int i : upper[j]) lower[i].push_back(j);
        if (parent[j] >= 0) children[parent[j]].push_back(j);
    }
    std::vector<int> mark(n_, -1);
    for (int j = 0; j < n_; ++j) {
        mark[j] = j;
        auto add = [&](int i) {
            if (mark[i] == j) return;
            mark[i] = j;
            below[j].push_back(i);
        };
        for (int i : lower[j]) add(i);
        for (int c : children[j])
            for (int i : below[c]) add(i);
        std::sort(below[j].begin(), below[j].end());
    }

    // Supernodes: start with one per column and merge each with the one just
    // before it (its last child) while that stores few extra zeros.
    nodes_.clear();
    for (int j = 0; j < n_; ++j) {
        Supernode s;
        s.first = j;
        s.width = 1;
        s.rows = below[j];
        while (!nodes_.empty()) {
            const Supernode& c = nodes_.back();
            if (c.rows.empty() || c.rows.front() != s.first) break;  // not its child
            const double height = s.width + static_cast<double>(s.rows.size());
            const double extra = c.width * (height - static_cast<double>(c.rows.size()));
            const double all = (c.width + s.width) * (c.width + height);
            if (extra > 0.0 && extra > kPadding * all) break;
            s.first = c.first;
            s.width += c.width;
            nodes_.pop_back();
        }
        nodes_.push_back(std::move(s));
    }

    const int ns = static_cast<int>(nodes_.size());
    std::vector<int> owner(n_);
    for (int s = 0; s < ns; ++s)
        for (int j = 0; j < nodes_[s].width; ++j) owner[nodes_[s].first + j] = s;
    std::vector<int> up(ns, -1);
    std::vector<int> where(n_, -1);
    for (int s = 0; s < ns; ++s)
        if (!nodes_[s].rows.empty()) {
            up[s] = owner[nodes_[s].rows.front()];
            nodes_[up[s]].children.push_back(s);
        }
    // Entries of A by supernode, and the way from each child into its parent.
    std::vector<std::vector<Entry>> entries(ns);
    for (int s = 0; s < ns; ++s) {
        Supernode& S = nodes_[s];
        for (int j = 0; j < S.width; ++j) where[S.first + j] = j;
        for (size_t r = 0; r < S.rows.size(); ++r) where[S.rows[r]] = S.width + static_cast<int>(r);
        for (int c : S.children)
            for (int i : nodes_[c].rows) nodes_[c].to_parent.push_back(where[i]);
        for (int j = 0; j < S.width; ++j) {
            const int b = order[S.first + j];
            // Column b of the lower triangle, and row b (columns before it).
            for (int col = 2 * b; col < 2 * b + 2; ++col)
                for (int k = outer[col]; k < outer[col + 1]; ++k) {
                    const int i = inner[k];
                    if (i < col) continue;
                    if (i / 2 == b || position_[i / 2] > S.first + j)
                        entries[s].push_back({k, 2 * where[position_[i / 2]] + i % 2, 2 * j + col % 2});
                }
        }
        const double w = S.width, h = S.width + static_cast<double>(S.rows.size());
        S.work = 8.0 * w * h * h + 100.0;
    }
    // Lower entries (i, col) whose row block is eliminated first: transposed.
    for (int col = 0; col < A.cols(); ++col)
        for (int k = outer[col]; k < outer[col + 1]; ++k) {
            const int i = inner[k], pi = position_[i / 2], pc = position_[col / 2];
            if (i / 2 <= col / 2 || pi > pc) continue;
            const Supernode& S = nodes_[owner[pi]];
            int row;
            if (pc < S.first + S.width) {
                row = pc - S.first;
            } else {
                row = S.width + static_cast<int>(std::lower_bound(S.rows.begin(), S.rows.end(), pc) - S.rows.begin());
            }
            entries[owner[pi]].push_back({k, 2 * row + col % 2, 2 * (pi - S.first) + i % 2});
        }
    entries_.clear();
    for (int s = 0; s < ns; ++s) {
        nodes_[s].entries_begin = static_cast<int>(entries_.size());
        entries_.insert(entries_.end(), entries[s].begin(), entries[s].end());
        nodes_[s].entries_end = static_cast<int>(entries_.size());
    }

    // Independent subtrees for the workers: split the largest until none is
    // more than a small share of the work.
    std::vector<double> subtree(ns);
    double total = 0.0;
    std::vector<int> open;
    for (int s = 0; s < ns; ++s) {
        subtree[s] += nodes_[s].work;
        total += nodes_[s].work;
        if (up[s] >= 0) subtree[up[s]] += subtree[s];
        else open.push_back(s);
    }
    top_.clear();
    std::vector<int> leaves;
    while (!open.empty()) {
        const int s = open.back();
        open.pop_back();
        if (subtree[s] <= total / 24.0) {
            leaves.push_back(s);
        } else {
            top_.push_back(s);
            open.insert(open.end(), nodes_[s].children.begin(), nodes_[s].children.end());
        }
    }
    std::sort(top_.begin(), top_.end());
    std::sort(leaves.begin(), leaves.end(), [&](int a, int b) {
        return subtree[a] != subtree[b] ? subtree[a] > subtree[b] : a < b;
    });
    tasks_.clear();
    double load = 0.0;
    for (int root : leaves) {
        // Small subtrees share a job.
        if (tasks_.empty() || load + subtree[root] > total / 24.0) {
            tasks_.emplace_back();
            load = 0.0;
        }
        load += subtree[root];
        std::vector<int> stack{root};
        const size_t begin = tasks_.back().size();
        while (!stack.empty()) {
            const int s = stack.back();
            stack.pop_back();
            tasks_.back().push_back(s);
            stack.insert(stack.end(), nodes_[s].children.begin(), nodes_[s].children.end());
        }
        std::sort(tasks_.back().begin() + static_cast<long>(begin), tasks_.back().end());
    }
}

void BlockLdlt::eliminate(int index, const double* values, WorkerPool* pool) {
    Supernode& S = nodes_[index];
    const int w = 2 * S.width, below = 2 * static_cast<int>(S.rows.size()), h = w + below;
    S.panel.setZero(h, w);
    S.update.setZero(below, below);
    S.negative = 0;
    S.ok = true;

    for (int k = S.entries_begin; k < S.entries_end; ++k) S.panel(entries_[k].row, entries_[k].col) += values[entries_[k].value];
    for (int c : S.children) {
        const Supernode& C = nodes_[c];
        const int m = static_cast<int>(C.to_parent.size());
        for (int j = 0; j < m; ++j)
            for (int q = 0; q < 2; ++q) {
                const int col = 2 * C.to_parent[j] + q;
                const double* from = C.update.data() + static_cast<Eigen::Index>(2 * j + q) * 2 * m;
                Eigen::MatrixXd& F = col < w ? S.panel : S.update;
                const int shift = col < w ? 0 : w;
                double* to = F.data() + static_cast<Eigen::Index>(col - shift) * F.rows();
                for (int i = j; i < m; ++i) {
                    const int row = 2 * C.to_parent[i] - shift;
                    to[row] += from[2 * i];
                    to[row + 1] += from[2 * i + 1];
                }
            }
    }

    // Dense L D L^T of the panel, a few columns at a time.
    for (int a = 0; a < w; a += kPanel) {
        const int b = std::min(w, a + kPanel);
        for (int j = a; j < b; ++j) {
            const double d = S.panel(j, j);
            if (!std::isfinite(d) || d == 0.0) {
                S.ok = false;
                return;
            }
            S.negative += d < 0.0;
            for (int k = j + 1; k < b; ++k) {
                const double f = S.panel(k, j) / d;
                if (f != 0.0) S.panel.col(k).tail(h - k) -= f * S.panel.col(j).tail(h - k);
            }
            S.panel.col(j).tail(h - j - 1) /= d;
        }
        if (b < w) {
            const Eigen::MatrixXd LD = S.panel.block(b, a, w - b, b - a) * S.panel.diagonal().segment(a, b - a).asDiagonal();
            S.panel.block(b, b, h - b, w - b).noalias() -= S.panel.block(b, a, h - b, b - a) * LD.transpose();
        }
    }
    if (below == 0) return;

    const auto L = S.panel.bottomRows(below);
    const Eigen::MatrixXd LD = L * S.panel.diagonal().asDiagonal();
    const int strips = (below + kStrip - 1) / kStrip;
    auto subtract = [&](int begin, int end) {
        for (int s = begin; s < end; ++s) {
            const int j = s * kStrip, n = std::min(kStrip, below - j);
            S.update.block(j, j, below - j, n).noalias() -= L.bottomRows(below - j) * LD.middleRows(j, n).transpose();
        }
    };
    if (pool) pool->run(strips, subtract, 1);
    else subtract(0, strips);
}

bool BlockLdlt::factorize(const Matrix& A, WorkerPool& pool) {
    const auto n_outer = static_cast<size_t>(A.outerSize()) + 1;
    const auto nnz = static_cast<size_t>(A.nonZeros());
    const bool same = outer_.size() == n_outer && inner_.size() == nnz &&
                      std::equal(outer_.begin(), outer_.end(), A.outerIndexPtr()) &&
                      std::equal(inner_.begin(), inner_.end(), A.innerIndexPtr());
    if (!same) {
        analyse(A);
        outer_.assign(A.outerIndexPtr(), A.outerIndexPtr() + n_outer);
        inner_.assign(A.innerIndexPtr(), A.innerIndexPtr() + nnz);
    }
    const double* values = A.valuePtr();
    pool.run(static_cast<int>(tasks_.size()), [&](int begin, int end) {
        for (int t = begin; t < end; ++t)
            for (int s : tasks_[t]) {
                eliminate(s, values, nullptr);
                if (!nodes_[s].ok) return;
            }
    }, 1);
    for (const auto& task : tasks_)
        for (int s : task)
            if (!nodes_[s].ok) return false;
    for (int s : top_) {
        eliminate(s, values, &pool);
        if (!nodes_[s].ok) return false;
    }
    negative_ = 0;
    for (const Supernode& s : nodes_) negative_ += s.negative;
    return true;
}

Eigen::VectorXd BlockLdlt::solve(const Eigen::VectorXd& b) const {
    Eigen::VectorXd x(2 * n_);
    std::vector<int> block_at(n_);
    for (int i = 0; i < n_; ++i) {
        block_at[position_[i]] = i;
        x.segment<2>(2 * position_[i]) = b.segment<2>(2 * i);
    }
    Eigen::VectorXd t;
    for (const Supernode& s : nodes_) {
        const int w = 2 * s.width;
        auto y = x.segment(2 * s.first, w);
        s.panel.topRows(w).triangularView<Eigen::UnitLower>().solveInPlace(y);
        if (s.rows.empty()) continue;
        t.noalias() = s.panel.bottomRows(2 * s.rows.size()) * y;
        for (size_t r = 0; r < s.rows.size(); ++r) x.segment<2>(2 * s.rows[r]) -= t.segment<2>(2 * r);
    }
    for (auto it = nodes_.rbegin(); it != nodes_.rend(); ++it) {
        const Supernode& s = *it;
        const int w = 2 * s.width;
        auto y = x.segment(2 * s.first, w);
        y.array() /= s.panel.diagonal().array();
        if (!s.rows.empty()) {
            t.resize(2 * s.rows.size());
            for (size_t r = 0; r < s.rows.size(); ++r) t.segment<2>(2 * r) = x.segment<2>(2 * s.rows[r]);
            y.noalias() -= s.panel.bottomRows(2 * s.rows.size()).transpose() * t;
        }
        s.panel.topRows(w).triangularView<Eigen::UnitLower>().transpose().solveInPlace(y);
    }
    Eigen::VectorXd out(2 * n_);
    for (int k = 0; k < n_; ++k) out.segment<2>(2 * block_at[k]) = x.segment<2>(2 * k);
    return out;
}

}  // namespace skinsim
