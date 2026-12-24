// How fine the mesh should be, and where.
//
// A size field gives the wanted triangle edge length h(X) at every rest point
// X of the sheet. The mesher follows it, so the mesh can be fine where the
// answer changes quickly (incision lips and tips, skin pulled by forceps, a
// flap's corners) and coarse everywhere else.
//
// It is stored as values on a regular background grid. Requests ("at most
// 0.6 mm here") are collected with min(), then grade() limits how fast the size
// may grow with distance: neighbouring triangles of very different size have
// bad angles, and linear triangles with bad angles give bad stresses.
#pragma once

#include <vector>

#include <Eigen/Core>

#include "skinsim/mesh.hpp"

namespace skinsim {

struct SheetGeometry;

// The coarse size can be halved this many times: 2.5 mm -> 0.31 mm.
inline constexpr int kMaxSizeLevel = 3;

class SizeField {
public:
    SizeField() = default;  // empty: asks for nothing
    // Uniform field at the geometry's element size.
    explicit SizeField(const SheetGeometry& g);

    bool empty() const { return h_.empty(); }
    double coarse() const { return coarse_; }
    double cell() const { return cell_; }

    // Wanted edge length at rest point X (bilinear between grid values;
    // clamped to the sheet).
    double at(const Eigen::Vector2d& X) const;
    // Ask for edges of at most h at X, or everywhere inside a triangle.
    void request(const Eigen::Vector2d& X, double h);
    void request(const Eigen::Vector2d& a, const Eigen::Vector2d& b, const Eigen::Vector2d& c, double h);
    // Combine with another field of the same geometry: the finer one wins.
    void request(const SizeField& other);
    // Let the size grow by at most `slope` mm per mm of distance.
    void grade(double slope);
    // Every size times `factor` (never above the coarse size).
    void scale(double factor);
    // Never finer than `floor`.
    void clamp_below(double floor);

    // How many times the mesher halves the coarse spacing at X to meet the
    // wanted size (up to 10% coarser than asked is accepted).
    int level_at(const Eigen::Vector2d& X) const { return level(at(X)); }
    // Roughly how many vertices a mesh following this field has: a vertex of
    // an equilateral mesh with edge h owns an area of sqrt(3)/2 h^2.
    double predicted_vertices() const;
    // Largest ratio this(X) / other(X): 2 = the other one wants half the size somewhere.
    double max_ratio_over(const SizeField& other) const;

private:
    int level(double h) const;
    int index(int i, int j) const { return j * nx_ + i; }
    Eigen::Vector2d origin_ = Eigen::Vector2d::Zero();
    double coarse_ = 0.0, cell_ = 1.0;
    int nx_ = 0, ny_ = 0;  // grid points
    std::vector<double> h_;
};

// How fast the element size may grow away from a fine spot, mm per mm. 0.3
// gives rows of triangles each ~1.3x the previous one.
inline constexpr double kSizeGrading = 0.3;

// The size field the skin's current deformation asks for (graded).
//
// Two reasons to refine:
//  - Error. Strain is constant inside a linear triangle, so where the strain
//    varies the mesh shows it as steps. Averaging F over the triangles around
//    each vertex gives a smoother, more accurate strain; how far a triangle's
//    own F is from it estimates the triangle's error (the Zienkiewicz-Zhu
//    recovery estimator). That error shrinks in proportion to the triangle, so
//    the size that would meet `strain_error` follows directly.
//  - Stretch. A triangle stretched by lambda covers lambda times its length on
//    screen; its rest size is limited so that it never spans more than the
//    coarse element size as displayed.
// `positions`: current vertex positions (2 x N).
SizeField deformation_sizing(const SheetGeometry& g, const TriMesh& mesh, const Eigen::Matrix2Xd& positions,
                             double strain_error);

}  // namespace skinsim
