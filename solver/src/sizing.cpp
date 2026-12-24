#include "skinsim/sizing.hpp"

#include <algorithm>
#include <cmath>

#include <Eigen/LU>

#include "skinsim/mesher.hpp"

namespace skinsim {

SizeField::SizeField(const SheetGeometry& geometry) {
    const SheetGeometry g = sanitized(geometry);
    coarse_ = g.element_size;
    // Fine enough to place the smallest elements; capped for huge sheets.
    cell_ = std::max(g.finest_size(), std::max(g.width, g.height) / 500.0);
    origin_ = Eigen::Vector2d(-0.5 * g.width, -0.5 * g.height);
    nx_ = static_cast<int>(std::ceil(g.width / cell_)) + 1;
    ny_ = static_cast<int>(std::ceil(g.height / cell_)) + 1;
    h_.assign(static_cast<size_t>(nx_) * ny_, coarse_);
}

double SizeField::at(const Eigen::Vector2d& X) const {
    if (empty()) return coarse_;
    const double u = std::clamp((X.x() - origin_.x()) / cell_, 0.0, nx_ - 1.0);
    const double v = std::clamp((X.y() - origin_.y()) / cell_, 0.0, ny_ - 1.0);
    const int i = std::min(static_cast<int>(u), std::max(0, nx_ - 2)), j = std::min(static_cast<int>(v), std::max(0, ny_ - 2));
    const int i1 = std::min(i + 1, nx_ - 1), j1 = std::min(j + 1, ny_ - 1);
    const double s = u - i, t = v - j;
    return (1 - t) * ((1 - s) * h_[index(i, j)] + s * h_[index(i1, j)]) +
           t * ((1 - s) * h_[index(i, j1)] + s * h_[index(i1, j1)]);
}

void SizeField::request(const Eigen::Vector2d& X, double h) {
    if (empty() || !X.allFinite() || !(h > 0.0)) return;
    const int i = std::clamp(static_cast<int>(std::lround((X.x() - origin_.x()) / cell_)), 0, nx_ - 1);
    const int j = std::clamp(static_cast<int>(std::lround((X.y() - origin_.y()) / cell_)), 0, ny_ - 1);
    h_[index(i, j)] = std::min(h_[index(i, j)], h);
}

void SizeField::request(const Eigen::Vector2d& a, const Eigen::Vector2d& b, const Eigen::Vector2d& c, double h) {
    if (empty() || !(h < coarse_)) return;
    request((a + b + c) / 3.0, h);  // a triangle smaller than a cell may contain no grid point
    const Eigen::Vector2d lo = (a.cwiseMin(b).cwiseMin(c) - origin_) / cell_;
    const Eigen::Vector2d hi = (a.cwiseMax(b).cwiseMax(c) - origin_) / cell_;
    for (int j = std::max(0, static_cast<int>(std::ceil(lo.y()))); j <= std::min(ny_ - 1, static_cast<int>(hi.y())); ++j)
        for (int i = std::max(0, static_cast<int>(std::ceil(lo.x()))); i <= std::min(nx_ - 1, static_cast<int>(hi.x())); ++i) {
            const Eigen::Vector2d p = origin_ + cell_ * Eigen::Vector2d(i, j);
            if (barycentric(a, b, c, p).minCoeff() >= -1e-9) h_[index(i, j)] = std::min(h_[index(i, j)], h);
        }
}

void SizeField::request(const SizeField& other) {
    if (other.h_.size() != h_.size() || other.nx_ != nx_) return;
    for (size_t k = 0; k < h_.size(); ++k) h_[k] = std::min(h_[k], other.h_[k]);
}

// The largest field below the requests whose slope is limited: h(X) = min over
// Y of (h(Y) + slope |X - Y|). Computed like a distance transform, sweeping
// the grid forwards and backwards; steps to the 8 neighbours measure distance
// to within 8%, which is plenty here.
void SizeField::grade(double slope) {
    const double d1 = slope * cell_, d2 = std::sqrt(2.0) * d1;
    auto pull = [&](int i, int j, int di, int dj, double d) {
        const int a = i + di, b = j + dj;
        if (a < 0 || a >= nx_ || b < 0 || b >= ny_) return;
        h_[index(i, j)] = std::min(h_[index(i, j)], h_[index(a, b)] + d);
    };
    for (int j = 0; j < ny_; ++j) {
        for (int i = 0; i < nx_; ++i) {
            pull(i, j, -1, 0, d1);
            pull(i, j, 0, -1, d1);
            pull(i, j, -1, -1, d2);
            pull(i, j, 1, -1, d2);
        }
        for (int i = nx_ - 1; i >= 0; --i) pull(i, j, 1, 0, d1);
    }
    for (int j = ny_ - 1; j >= 0; --j) {
        for (int i = nx_ - 1; i >= 0; --i) {
            pull(i, j, 1, 0, d1);
            pull(i, j, 0, 1, d1);
            pull(i, j, 1, 1, d2);
            pull(i, j, -1, 1, d2);
        }
        for (int i = 0; i < nx_; ++i) pull(i, j, -1, 0, d1);
    }
}

void SizeField::scale(double factor) {
    for (double& h : h_) h = std::min(coarse_, h * factor);
}

void SizeField::clamp_below(double floor) {
    for (double& h : h_) h = std::max(h, std::min(floor, coarse_));
}

int SizeField::level(double h) const {
    return std::clamp(static_cast<int>(std::ceil(std::log2(coarse_ / h) - 0.15)), 0, kMaxSizeLevel);
}

double SizeField::predicted_vertices() const {
    double n = 0.0;
    for (double wanted : h_) {
        const double h = coarse_ / (1 << level(wanted));
        n += cell_ * cell_ / (0.5 * std::sqrt(3.0) * h * h);
    }
    return n;
}

double SizeField::max_ratio_over(const SizeField& other) const {
    if (other.h_.size() != h_.size() || other.nx_ != nx_) return 1e300;
    double r = 0.0;
    for (size_t k = 0; k < h_.size(); ++k) r = std::max(r, h_[k] / other.h_[k]);
    return r;
}

SizeField deformation_sizing(const SheetGeometry& geometry, const TriMesh& mesh, const Eigen::Matrix2Xd& x,
                             double strain_error) {
    const SheetGeometry g = sanitized(geometry);
    SizeField field(g);
    const int nt = mesh.triangle_count(), nv = mesh.vertex_count();
    std::vector<Eigen::Matrix2d> F(nt, Eigen::Matrix2d::Identity());
    std::vector<double> area(nt, 0.0);
    std::vector<Eigen::Matrix2d> smooth(nv, Eigen::Matrix2d::Zero());
    std::vector<double> weight(nv, 0.0);
    for (int t = 0; t < nt; ++t) {
        const Triangle& tri = mesh.triangles[t];
        Eigen::Matrix2d Dm, Ds;
        Dm << mesh.rest_positions.col(tri[1]) - mesh.rest_positions.col(tri[0]),
            mesh.rest_positions.col(tri[2]) - mesh.rest_positions.col(tri[0]);
        Ds << x.col(tri[1]) - x.col(tri[0]), x.col(tri[2]) - x.col(tri[0]);
        area[t] = 0.5 * Dm.determinant();
        if (!(area[t] > 1e-12)) continue;
        F[t] = Ds * Dm.inverse();
        // Lips have their own vertices, so this never averages across a wound.
        for (int v : tri) {
            smooth[v] += area[t] * F[t];
            weight[v] += area[t];
        }
    }
    for (int v = 0; v < nv; ++v)
        if (weight[v] > 0.0) smooth[v] /= weight[v];

    for (int t = 0; t < nt; ++t) {
        if (!(area[t] > 1e-12) || !F[t].allFinite()) continue;
        const Triangle& tri = mesh.triangles[t];
        double err2 = 0.0;
        for (int v : tri) err2 += (smooth[v] - F[t]).squaredNorm() / 3.0;
        const double size = std::sqrt(4.0 / std::sqrt(3.0) * area[t]);  // edge of the equilateral triangle of this area
        // One estimate is only trusted to within a factor 2 either way; the
        // next adaptation, on the better mesh, continues from there.
        double h = size * std::clamp(strain_error / std::max(std::sqrt(err2), 1e-12), 0.5, 2.0);
        // Largest stretch: the larger singular value of F.
        const double a = F[t].squaredNorm(), d = F[t].determinant();
        const double stretch = std::sqrt(0.5 * (a + std::sqrt(std::max(0.0, a * a - 4.0 * d * d))));
        h = std::min(h, g.element_size / std::max(1.0, stretch));
        field.request(mesh.rest_positions.col(tri[0]), mesh.rest_positions.col(tri[1]), mesh.rest_positions.col(tri[2]),
                      std::max(h, g.finest_size()));
    }
    field.grade(kSizeGrading);
    return field;
}

}  // namespace skinsim
