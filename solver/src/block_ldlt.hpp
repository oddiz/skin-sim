// BlockLdlt: a fast direct solver for the symmetric sparse systems of
// Newton's method, A = L D L^T (L unit lower triangular, D diagonal).
//
// Why not Eigen's SimplicialLDLT: it computes L one number at a time. Most
// columns of L share their pattern with their neighbours, so they can be
// grouped ("supernodes") and the work done on small dense blocks, which is
// what processors are fast at, and separate parts of the sheet can be
// factorised on separate cores. Same method, same accuracy, several times
// faster (this is the "multifrontal" method, Duff & Reid 1983).
//
// Each supernode gathers its own matrix entries and the leftovers ("update")
// of the supernodes below it in the elimination tree, eliminates its columns
// and passes its own update up. Contributions are always added in the same
// order, so the result does not depend on the number of threads.
//
// No pivoting: A must be positive definite, or "quasi-definite"
// [ P  V ; V^T  -Q ] with P and Q positive definite, which has an L D L^T
// for every ordering (Vanderbei 1995). The number of negative pivots equals
// the number of negative eigenvalues (Sylvester), which is how the caller
// learns whether the matrix was what it hoped for.
#pragma once

#include <vector>

#include <Eigen/Core>
#include <Eigen/SparseCore>

#include "parallel.hpp"

namespace skinsim {

class BlockLdlt {
public:
    using Matrix = Eigen::SparseMatrix<double>;

    // A: compressed, of even size; unknowns 2i and 2i+1 belong together (a
    // vertex's x and y). Only entries on and below the diagonal are read.
    // The symbolic work is kept while A's pattern stays the same.
    // False if a pivot is zero or not finite.
    bool factorize(const Matrix& A, WorkerPool& pool);
    int negative_pivots() const { return negative_; }
    Eigen::VectorXd solve(const Eigen::VectorXd& b) const;

private:
    struct Supernode {
        int first = 0, width = 0;     // its columns, in blocks (elimination order)
        std::vector<int> rows;        // block rows below them
        std::vector<int> children;
        std::vector<int> to_parent;   // where each of `rows` lies in the parent's front
        int entries_begin = 0, entries_end = 0;
        double work = 0.0;
        Eigen::MatrixXd panel;        // its columns of L (and D on the diagonal)
        Eigen::MatrixXd update;       // lower triangle: what it subtracts further up
        int negative = 0;
        bool ok = true;
    };
    struct Entry {
        int value;     // index into A's values
        int row, col;  // in the supernode's panel
    };

    void analyse(const Matrix& A);
    void eliminate(int s, const double* values, WorkerPool* pool);

    int n_ = 0;  // blocks
    std::vector<int> outer_, inner_;   // pattern the analysis was made for
    std::vector<int> position_;        // block -> place in the elimination order
    std::vector<Supernode> nodes_;     // children before parents
    std::vector<Entry> entries_;       // grouped by supernode
    std::vector<std::vector<int>> tasks_;  // disjoint subtrees, for the workers
    std::vector<int> top_;             // the rest, in order
    int negative_ = 0;
};

}  // namespace skinsim
