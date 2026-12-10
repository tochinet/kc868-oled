//// 24x24 vector weather icons built from AtomGL primitives.
////
//// Design notes (AtomVM 0.8.0-dev + AtomGL):
//// - AtomGL does not support a raw 1-bit `bitmap` command, and its `image` command
////   requires 4-byte-per-pixel `rgba8888` buffers (2,304 bytes per 24x24 icon).
//// - Instead, icons are composed from lightweight vector primitives (`circle`, `rounded_rect`,
////   `polygon`, `rect`) that take ~40 bytes of RAM and scale cleanly from the 128x64
////   monochrome SSD1306 to the future 320x240 color ILI9341 AZ-Touch.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom

@external(erlang, "gleam_stdlib", "identity")
fn to_dyn(val: a) -> Dynamic

pub type IconKind {
  Sun
  PartlyCloudy
  Cloud
  Rain
  Snow
  Storm
}

/// Maps Open-Meteo WMO weather interpretation codes to an `IconKind`.
pub fn code_to_icon(wmo_code: Int) -> IconKind {
  case wmo_code {
    0 | 1 -> Sun
    2 -> PartlyCloudy
    3 | 45 | 48 -> Cloud
    51 | 53 | 55 | 61 | 63 | 65 | 80 | 81 | 82 -> Rain
    71 | 73 | 75 | 77 | 85 | 86 -> Snow
    95 | 96 | 99 -> Storm
    _ -> Cloud
  }
}

// --- Private AtomGL Tuple Builders ---

fn circle(cx: Int, cy: Int, r: Int) -> Dynamic {
  to_dyn(#(atom.create("circle"), cx, cy, r, 0xFFFFFF))
}

fn rect(x: Int, y: Int, w: Int, h: Int) -> Dynamic {
  to_dyn(#(atom.create("rect"), x, y, w, h, 0xFFFFFF))
}

fn rrect(x: Int, y: Int, w: Int, h: Int, r: Int) -> Dynamic {
  to_dyn(#(atom.create("rounded_rect"), x, y, w, h, r, 0xFFFFFF))
}

fn poly(pts: List(#(Int, Int))) -> Dynamic {
  let dyn_pts = list_to_dyn_pts(pts, [])
  to_dyn(#(atom.create("polygon"), dyn_pts, 0xFFFFFF))
}

fn list_to_dyn_pts(
  pts: List(#(Int, Int)),
  acc: List(Dynamic),
) -> List(Dynamic) {
  case pts {
    [] -> reverse_dyn(acc, [])
    [#(px, py), ..rest] -> list_to_dyn_pts(rest, [to_dyn(#(px, py)), ..acc])
  }
}

fn reverse_dyn(items: List(Dynamic), acc: List(Dynamic)) -> List(Dynamic) {
  case items {
    [] -> acc
    [h, ..t] -> reverse_dyn(t, [h, ..acc])
  }
}

/// Asymmetric cloud: larger left puff (R=5), smaller right puff (R=4), rounded flat base.
fn asymmetric_cloud(x: Int, y: Int) -> List(Dynamic) {
  [
    circle(x + 9, y + 6, 5),
    circle(x + 16, y + 8, 4),
    rrect(x + 2, y + 7, 20, 7, 3),
  ]
}

/// Returns a list of AtomGL primitives for a 24x24 weather icon at top-left `(x, y)`.
pub fn atomgl_icon(x: Int, y: Int, kind: IconKind) -> List(Dynamic) {
  case kind {
    Sun -> [
      circle(x + 11, y + 11, 5),
      // 4 cardinal rays (N, S, W, E)
      rect(x + 11, y + 1, 2, 3),
      rect(x + 11, y + 19, 2, 3),
      rect(x + 1, y + 11, 3, 2),
      rect(x + 19, y + 11, 3, 2),
      // 4 diagonal rays (NW, NE, SW, SE)
      poly([
        #(x + 3, y + 4),
        #(x + 5, y + 3),
        #(x + 7, y + 5),
        #(x + 5, y + 7),
      ]),
      poly([
        #(x + 18, y + 3),
        #(x + 20, y + 4),
        #(x + 18, y + 7),
        #(x + 16, y + 5),
      ]),
      poly([
        #(x + 5, y + 16),
        #(x + 7, y + 18),
        #(x + 5, y + 20),
        #(x + 3, y + 18),
      ]),
      poly([
        #(x + 16, y + 18),
        #(x + 18, y + 16),
        #(x + 20, y + 18),
        #(x + 18, y + 20),
      ]),
    ]
    PartlyCloudy -> [
      // Sun peeking top-right
      circle(x + 16, y + 6, 4),
      rect(x + 16, y + 0, 1, 2),
      rect(x + 21, y + 6, 2, 1),
      rect(x + 20, y + 1, 2, 2),
      // Asymmetric cloud foreground
      circle(x + 8, y + 11, 5),
      circle(x + 15, y + 13, 4),
      rrect(x + 1, y + 12, 19, 7, 3),
    ]
    Cloud -> asymmetric_cloud(x, y + 4)
    Rain -> [
      // Slanted diagonal rain streaks
      poly([
        #(x + 7, y + 15),
        #(x + 9, y + 15),
        #(x + 7, y + 21),
        #(x + 5, y + 21),
      ]),
      poly([
        #(x + 12, y + 15),
        #(x + 14, y + 15),
        #(x + 12, y + 21),
        #(x + 10, y + 21),
      ]),
      poly([
        #(x + 17, y + 15),
        #(x + 19, y + 15),
        #(x + 17, y + 21),
        #(x + 15, y + 21),
      ]),
      ..asymmetric_cloud(x, y)
    ]
    Snow -> [
      // Round snowflakes
      circle(x + 6, y + 17, 1),
      circle(x + 12, y + 20, 1),
      circle(x + 18, y + 17, 1),
      ..asymmetric_cloud(x, y)
    ]
    Storm -> [
      // Jagged polygon lightning bolt
      poly([
        #(x + 12, y + 13),
        #(x + 15, y + 13),
        #(x + 12, y + 17),
        #(x + 15, y + 17),
        #(x + 9, y + 23),
        #(x + 11, y + 18),
        #(x + 9, y + 18),
      ]),
      ..asymmetric_cloud(x, y)
    ]
  }
}
