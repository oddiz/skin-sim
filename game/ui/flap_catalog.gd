class_name FlapCatalog
extends RefCounted
## The local flaps the Flap tool can design, with a short teaching card for
## each: how the skin moves, where it is used, how it is drawn, what to
## watch for. The geometry itself lives in the solver (solver/src/flaps.cpp);
## `type` is the solver's FlapType number.
##
## Grouped the way surgeons classify local flaps, by movement: advancement
## (slides forward), rotation (swings around a pivot), transposition (lifted
## over a bridge of intact skin). Interpolation flaps, whose pedicle crosses
## intact skin, need a third dimension; they are listed in OTHERS only.
##
## `steps` says how to draw it, numbered as on the drawing (flap_diagram.gd).
##
## `shape` lists the SkinSheet properties that change the design, shown in
## the strip only for this flap. `ratio` is the length : width the flap
## starts with when picked (the same slider means different things per flap).

const FAMILIES := ["Advancement", "Rotation", "Transposition"]

const FLAPS := [
	{"type": 0, "family": 0, "name": "Advancement (U-flap)",
		"short": "Slides straight forward into a squared-off defect.",
		"moves": "The skin beside the defect is freed by two parallel incisions and slides straight forward. Nothing rotates.",
		"uses": "Forehead, eyebrow, helical rim, upper lip: where the incisions can lie in parallel lines (forehead creases, the brow, the vermilion).",
		"steps": [
			"Square off the defect. Its side W is the lesion plus the margin on both sides.",
			"Draw two parallel limbs back from its corners, ideally along the RSTL, each L long. On the face keep L up to about 3 × W.",
			"Optional: a Burow's triangle outside the end of each limb takes up the longer outer lip.",
		],
		"watch": "The outer lips of the incisions are longer than the flap's sides: dog-ears form at the base. Burow's triangles remove them. A long narrow flap risks its tip.",
		"shape": ["flap_length_ratio", "flap_burow"], "ratio": 3.0},
	{"type": 3, "family": 0, "name": "H-plasty (bilateral advancement)",
		"short": "Two advancement flaps from opposite sides meet in the middle.",
		"moves": "Two advancement flaps, one from each side, each slides half the width of the defect.",
		"uses": "Forehead and brow (the incisions lie in horizontal creases), scalp: where one flap would have to be too long.",
		"steps": [
			"Make a square defect, side W.",
			"Extend two opposite edges both ways: four parallel limbs, each about 1 to 1.5 × W. Each flap moves half of W.",
			"Optional: a Burow's triangle outside the end of each limb.",
		],
		"watch": "Four limb ends, four possible dog-ears (Burow's triangles). More scar than a single flap, in exchange for less tension.",
		"shape": ["flap_length_ratio", "flap_burow"], "ratio": 1.5},
	{"type": 4, "family": 0, "name": "A-T plasty (O-T)",
		"short": "A triangle closed by sliding its sides together: a T-shaped scar.",
		"moves": "The skin on both sides of a triangular defect slides towards the middle along a straight base line, and the triangle's sides meet as the T's stem.",
		"uses": "Defects beside a straight anatomical line: hairline, eyebrow, vermilion border, alar crease. The T's bar hides in that line.",
		"steps": [
			"Turn the defect into an equal-sided triangle, its base on the line the T's bar should lie in (hairline, brow, vermilion).",
			"Extend the base both ways along that line, each side by 1.5 × W.",
			"The two base corners meet in the middle; the triangle's sides close as the T's stem.",
		],
		"watch": "The highest tension is at the T junction. Base limbs that are too short pull the corners.",
		"shape": []},
	{"type": 5, "family": 0, "name": "V-Y island advancement",
		"short": "A triangle on its subcutaneous pedicle slides in; the V closes as a Y.",
		"moves": "A triangle of skin is cut free all round but stays attached underneath, on its subcutaneous pedicle (fat with perforating vessels), and slides into the defect. The V left behind closes as a Y.",
		"uses": "Upper lip, nasal sidewall, cheek, medial canthus, fingertip (Atasoy, Kutler).",
		"steps": [
			"Excise the lesion as a circle, W across.",
			"Let the two legs leave the circle as tangents, so no thin wedge is left.",
			"Bring them together at an apex along the RSTL, about 2 × W from the defect's centre. Cut through the skin only: the fat beneath is the pedicle. The V closes as a Y.",
		],
		"watch": "Never undermine under the island: its blood supply comes from below. Here too it keeps its attachment (only its edges are freed), so it moves less than a flap.",
		"shape": ["flap_length_ratio"], "ratio": 2.0},
	{"type": 6, "family": 0, "name": "Keystone (Behan)",
		"short": "A curved island beside a fusiform defect, with a V-Y at each end.",
		"moves": "A keystone-shaped island on its perforators advances across the defect; each of its ends closes as a V-Y, recruiting skin from the sides.",
		"uses": "Trunk and limbs (back, lower leg) after skin cancer excision: larger defects where a graft would be the alternative.",
		"steps": [
			"Draw a fusiform defect along the RSTL, three times as long as its width W.",
			"On the laxer side, leave each tip at 90° to the defect's edge, for one W.",
			"Join the two ends with an arc parallel to the defect's edge: the island is as wide as the defect. Do not undermine it.",
		],
		"watch": "Do not undermine the island (perforators). The tension is shared by the two V-Y ends.",
		"shape": []},
	{"type": 1, "family": 1, "name": "Rotation",
		"short": "A semicircular flap swings around a pivot into a triangle.",
		"moves": "A curved flap rotates about a pivot point at the end of its arc. The arc is centred on the pivot, so its edge slides along itself.",
		"uses": "Scalp, cheek (Mustarde), dorsum of the nose (Rieger), sacrum and buttock.",
		"steps": [
			"Turn the defect into a triangle about twice as tall as W, the lesion plus its margin.",
			"From a corner of its base, swing an arc centred on the triangle's apex. Its length should be about 4 × W.",
			"The apex is the pivot; the uncut line from it to the arc's end is the flap's base.",
		],
		"watch": "The tension is greatest along the line from the pivot to the far corner. A back-cut shortens it, at the cost of the pedicle. A dog-ear forms at the pivot.",
		"shape": ["flap_arc_deg", "flap_mirror"]},
	{"type": 7, "family": 1, "name": "O-Z (double rotation)",
		"short": "Two rotation flaps from opposite sides each fill half of a round defect.",
		"moves": "Two rotation flaps, turning the same way, each fill half the defect; they meet along a diameter. The scar is an S (a Z).",
		"uses": "Scalp vertex and other areas of poor laxity; larger round defects of the trunk.",
		"steps": [
			"Excise the lesion as a circle, W across, and mark a diameter: the closure line.",
			"From one end of the diameter draw an arc, its centre one radius beyond the defect's edge.",
			"From the other end draw the same arc turned half round. The scar is an S.",
		],
		"watch": "Each flap's leading edge must shorten from a half circle to a straight line: expect puckering near the poles. Long incisions for the defect size.",
		"shape": ["flap_arc_deg", "flap_mirror"]},
	{"type": 2, "family": 2, "name": "Rhomboid (Limberg)",
		"short": "A rhombus of skin jumps across and turns 60 degrees into the defect.",
		"moves": "A copy of the defect is lifted from beside it, over a bridge of intact skin, and turned 60 degrees into place. The donor site closes in a line.",
		"uses": "Cheek, temple, nose, lower eyelid; on the trunk, the pilonidal sinus.",
		"steps": [
			"Draw a rhombus round the lesion: all sides s, angles 60° and 120°.",
			"Extend the short diagonal outward by one side length s.",
			"From its end draw a second limb, also s long, parallel to the rhombus' near side. Of the four possible flaps pick the one whose donor site closes across the RSTL.",
		],
		"watch": "The tightest point is the donor-site closure (the far corner of the flap to the far corner of the defect). Check it does not pull on a free margin (eyelid, lip).",
		"shape": ["flap_mirror"]},
	{"type": 8, "family": 2, "name": "Dufourmentel",
		"short": "A rhomboid variant: any rhombus angle, broader base, smaller turn.",
		"moves": "Like the Limberg, but the flap is wider at its base and turns less, so the tension spreads more evenly.",
		"uses": "The same sites as the Limberg, when the defect is not a 60 degree rhombus.",
		"steps": [
			"Draw a rhombus round the lesion, all sides s; its acute angle can be 50 to 90°.",
			"Extend the short diagonal and the near side (dashed). The first limb halves the angle between them and is s long.",
			"From its end draw the second limb, s long, parallel to the long diagonal.",
		],
		"watch": "Compare its key suture loads with the Limberg's on the same defect.",
		"shape": ["flap_rhombus_deg", "flap_mirror"]},
	{"type": 9, "family": 2, "name": "Bilobed (Zitelli)",
		"short": "Two lobes: the first fills the defect, the second fills the first's place.",
		"moves": "Two transposition lobes on one base, 45 degrees apart: the first fills the defect, the second fills the first's donor site, and the second's donor site closes in a line. Tension is moved to where there is laxity.",
		"uses": "Nasal tip and ala, defects up to about 1.5 cm, where the skin is thick and does not stretch.",
		"steps": [
			"Mark the pivot half of W (one defect radius) from the defect's edge, and join it to the defect with a Burow's triangle.",
			"Draw the first lobe 45° round the pivot, as wide as the defect.",
			"Draw the second lobe another 45° round, about 0.8 of W wide, with a pointed tip so that its donor site closes in a line.",
		],
		"watch": "Pincushioning (trapdoor) and alar retraction. Larger rotations (Esser's original 180 degrees) make dog-ears.",
		"shape": ["flap_mirror"]},
	{"type": 10, "family": 2, "name": "Z-plasty",
		"short": "Two triangles swap places: the central limb lengthens and turns ~90 degrees. (Planned with the marker.)",
		"moves": "No defect: two triangular flaps on either side of a central limb are transposed. The central limb gets longer and turns about 90 degrees.",
		"uses": "Releasing scar contractures and webs, turning a scar into the RSTL, breaking up a straight-line scar.",
		"steps": [
			"Draw the central limb along the scar or contracture, length L.",
			"From one end draw a lateral limb, also L long, at the chosen angle.",
			"From the other end draw its parallel on the opposite side. The tips swap places: 30 / 45 / 60 / 75 / 90° gain about 25 / 50 / 75 / 100 / 125 % in length.",
		],
		"watch": "Bigger angles gain more length but need more skin from the sides (more tension). The flap tips are the weak point: narrow ones lose their blood supply. Here the Z is drawn with the marker, not cut: the two flaps are lifted over each other, which a flat sheet of skin cannot do.",
		"shape": ["flap_z_angle_deg", "flap_mirror"]},
]

## Flaps not simulated here: their pedicle passes over intact skin
## (interpolation) or they are large versions of the designs above.
const OTHERS := [
	["Paramedian forehead", "Interpolation flap on the supratrochlear artery, for the nose. Its pedicle is divided after about 3 weeks."],
	["Nasolabial (melolabial)", "From the cheek, transposed or interpolated, for the ala and the upper lip."],
	["Abbe (cross-lip)", "Lip switch on the labial artery from the other lip, divided at 2 to 3 weeks."],
	["Note and banner flaps", "Small transposition flaps (a triangle, a finger of skin): relatives of the rhomboid."],
	["Webster 30 degree", "A rhomboid variant with a narrower flap and an M-plasty at the defect."],
	["Hatchet", "A rotation-advancement flap with a back-cut."],
	["Mustarde, Rieger (dorsal nasal)", "Large rotation flaps of the cheek and nose: try the Rotation design."],
]


static func by_type(type: int) -> Dictionary:
	for f in FLAPS:
		if f.type == type:
			return f
	return FLAPS[0]
