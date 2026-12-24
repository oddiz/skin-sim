// Unstructured meshing of the skin sheet with incisions, using CDT
// (constrained Delaunay triangulation, by artem-ogre).
//
// A Delaunay triangulation connects a set of points so that no point lies
// inside any triangle's circumscribed circle; among all triangulations of the
// same points it maximises the smallest angle, i.e. avoids thin triangles.
// "Constrained" means certain edges (the outline and the incisions) must
// appear in the mesh even where Delaunay would have chosen differently.
//
// CDT only connects the points it is given; it does no quality refinement.
// The quality comes from where we put the points. They follow a size field
// (sizing.hpp): fine along incisions, finest at their tips, corners and narrow
// gaps, fine where the skin's deformation asks for it, coarse elsewhere.
//   - the outline, at the wanted size,
//   - points along each incision, exactly on it, at the wanted size (the lips
//     need resolution: they will gape, be sutured, and carry the highest stress),
//   - interior "seed" points from nested hexagonal lattices (Delaunay turns a
//     hexagonal lattice into equilateral triangles, the best shape for linear
//     elements). Halving a lattice's spacing keeps all its points and adds
//     the edge midpoints, so each region simply uses the level it needs,
//   - minus seeds too close to an incision, then a few passes of smoothing
//     to even out the transitions,
//   - then a point in the middle of any triangle still too big or too thin
//     (Delaunay refinement).
// Finally the mesh is split along the incisions so each lip has its own nodes.
#pragma once

#include <Eigen/Core>
#include <Eigen/Geometry>

#include "skinsim/cuts.hpp"
#include "skinsim/mesh.hpp"
#include "skinsim/sizing.hpp"

namespace skinsim {

struct SheetGeometry {
    double width = 100.0;        // mm
    double height = 60.0;        // mm
    double element_size = 2.5;   // mm, triangle edge length where nothing asks for finer

    // Points along an incision are at most this far apart (mm).
    double cut_spacing() const { return 0.5 * element_size; }
    // How precisely a cut follows the drawn line (CutOptions::detail): small
    // compared with what a hand can place, ~0.6 mm at the default size.
    double cut_detail() const { return 0.25 * element_size; }
    // The smallest elements (the coarse size halved kMaxSizeLevel times), at incision tips and where the strain changes fastest.
    double finest_size() const { return element_size / (1 << kMaxSizeLevel); }
    // Incisions stay at least one element away from the outer border. The
    // border is pinned ("the skin continues beyond the window"), so a cut
    // reaching it would have nowhere to open into anyway, and keeping clear of
    // it means cut points never collide with border points.
    double cut_margin() const { return element_size; }
    Eigen::AlignedBox2d cut_bounds() const;
    // Cut options consistent with this geometry (snap distances, bounds).
    CutOptions cut_options() const;
};

// Clamp invalid values (zero, negative, NaN, absurdly many elements) to sane ones.
SheetGeometry sanitized(SheetGeometry g);

// The size field the mesher follows for these incisions, with `sizing` (extra
// refinement wanted, e.g. by deformation_sizing) added. Graded.
SizeField mesh_sizing(const SheetGeometry& g, const CutGraph& cuts, const SizeField& sizing);

// Number of smoothing passes the mesher uses (each followed by re-triangulation).
inline constexpr int kSmoothingPasses = 3;

// Mesh the rectangle (centred on the origin) with the given incisions.
// The result has CCW triangles, and TriMesh::cut_edges lists the incision lips.
// `cuts` must be a valid PSLG inside g.cut_bounds() (add_cut guarantees that);
// if it is not, the cuts are ignored and the plain sheet is returned.
// `excised`: rest points inside pieces of skin that have been cut out (see
// remove_islands); those pieces are left out of the mesh.
// `sizing`: extra refinement wanted (see deformation_sizing); the incisions'
// own needs are always added.
TriMesh mesh_sheet(const SheetGeometry& g, const CutGraph& cuts, const std::vector<Eigen::Vector2d>& excised = {},
                   const SizeField& sizing = SizeField{});

// --- Excision ---
// An "island" is a piece of skin that incisions have cut free all round: a
// connected set of triangles with no edge on the sheet's outer border.
// (Connected = sharing an edge; after the mesh is split along the incisions,
// the two lips of a cut share no edge, so a closed outline really separates.)
//
// Which piece of skin is rest point p on? 1 = an island (it can be excised),
// 0 = skin still attached to the border, -1 = not on skin.
int island_at(const TriMesh& mesh, const Eigen::Vector2d& p);
// Remove the islands containing the given rest points (others are ignored).
// Returns how many were removed. The remaining lips of their outlines stay
// in cut_edges: they are the edge of the defect.
int remove_islands(TriMesh& mesh, const std::vector<Eigen::Vector2d>& points);

// Triangle shape quality: 1 for equilateral, -> 0 for slivers, < 0 if inverted.
// q = 4 sqrt(3) area / (sum of squared edge lengths).
double triangle_quality(const Eigen::Vector2d& a, const Eigen::Vector2d& b, const Eigen::Vector2d& c);

// Smallest interior angle of a triangle, degrees. Meshing tests use it.
double min_angle_deg(const Eigen::Vector2d& a, const Eigen::Vector2d& b, const Eigen::Vector2d& c);

}  // namespace skinsim
