// Christmas star tree topper - parametric front face (webbed, 10 triangles)
//
// Geometry
//   The star outline (5 tips at radius R2, 5 inner vertices at radius R1) lies on
//   the print bed. The centre point C sits H above the bed. The 10 triangles
//   C-T-I (T = a tip, I = an adjacent inner vertex) make the front face.
//
// Webbing (identical in every triangle, see web_points())
//   The tip is closed by a bar AB at distance O from the tip T, measured along the
//   bisector of the tip angle. A sits on the ridge T-C, B on the outline T-I.
//   Four webbing bars meet at W, the crossing of the diagonals A-I and B-C:
//   A-W, W-I, B-W, W-C. Because they are crossing lines, the two angles at W
//   (above and below) are equal by construction, and the same for all 10 triangles.
//   The frame (T-C, C-I, T-I), the tip bar and all webbing are TH x TH square bars.
//
// Print: lay flat. The lowest bar face sits on z = 0, the centre at z = H.

// ---- parameters (mm) -------------------------------------------------------
R1 = 50;    // inner vertex radius
R2 = 120;   // tip radius
O  = 25;    // offset of the tip bar from the tip, along the tip bisector
TH = 3;     // bar thickness (webbing and frame)
H  = 10;    // height of the centre point above the bed

// ---- derived ---------------------------------------------------------------
N     = 5;              // number of tips
LIFT  = TH / 2;         // outline centre-lines, so the bars rest on z = 0
CEN   = [0, 0, H];      // centre point (centre-line height H)

// ---- helpers ---------------------------------------------------------------
function unit(v) = v / norm(v);

// Outline vertex j (0..2N-1), even = tip at R2, odd = inner vertex at R1.
// Tip 0 points straight up (+Y).
function node(j) =
    let(k = (j + 2 * N) % (2 * N),
        a = 90 + 180 / N * k,
        r = (k % 2 == 0) ? R2 : R1)
    [r * cos(a), r * sin(a), LIFT];

// Webbing nodes for triangle C-T-I:
// returns [A, B, W] = [ridge end of tip bar, outline end of tip bar, web meeting point]
function web_points(C, T, I) =
    let(
        u  = unit(unit(C - T) + unit(I - T)),          // tip bisector, pointing into the triangle
        A  = T + (O / ((C - T) * u)) * (C - T),         // tip bar on ridge T-C
        B  = T + (O / ((I - T) * u)) * (I - T),         // tip bar on outline T-I
        d1 = I - A,                                     // diagonal A -> I
        d2 = C - B,                                     // diagonal B -> C
        r  = B - A,
        n  = cross(d1, d2),
        s  = (cross(r, d2) * n) / (n * n),
        W  = A + s * d1                                 // crossing point
    ) [A, B, W];

// Square-section bar of thickness t from point a to point b
module rod(a, b, t = TH) {
    v = b - a;
    L = norm(v);
    z = v / L;
    x = unit(cross(abs(z[2]) < 0.9 ? [0, 0, 1] : [1, 0, 0], z));
    y = cross(z, x);
    multmatrix([[x[0], y[0], z[0], a[0]],
                [x[1], y[1], z[1], a[1]],
                [x[2], y[2], z[2], a[2]],
                [0,    0,    0,    1]])
        translate([-t / 2, -t / 2, 0]) cube([t, t, L]);
}

// One webbed triangle: frame, tip bar and four webbing bars meeting at W
module webbed_triangle(C, T, I) {
    p = web_points(C, T, I);
    A = p[0];
    B = p[1];
    W = p[2];

    // frame: tip ridge, centre spoke, outline
    rod(T, C);
    rod(C, I);
    rod(T, I);

    // tip bar closing the triangle at offset O
    rod(A, B);

    // four webbing bars meeting at W
    rod(A, W);
    rod(W, I);
    rod(B, W);
    rod(W, C);
}

// The whole front face: 5 tips x 2 triangles = 10 webbed triangles
module star_front() {
    for (t = [0 : 2 : 2 * N - 2])
        for (s = [-1, 1])
            webbed_triangle(CEN, node(t), node(t + s));
}

// ---- checks / info ---------------------------------------------------------
// Angle at W between the bars to A and to C (the "alpha" in the sketch).
// The opposite angle at W (between the bars to B and to I) is equal to it.
function web_alpha() =
    let(p = web_points(CEN, node(0), node(-1)))
    acos(unit(p[0] - p[2]) * unit(CEN - p[2]));

assert(O > 0, "O must be positive");
assert(R1 > 0 && R2 > R1, "need R2 > R1 > 0");
echo(str("webbing angle alpha = ", web_alpha(), " deg"));

star_front();
