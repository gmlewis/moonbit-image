// Deterministic median-cut palette builder, RGBA quantizer, and diff frames.

///|
priv struct ColorBox {
  samples : Array[@color.RGBA]
}

///|
fn box_ranges(box : ColorBox) -> (Int32, Int32, Int32) {
  let samples = box.samples
  let first = samples[0]
  let mut rmin = first.r.to_int()
  let mut rmax = rmin
  let mut gmin = first.g.to_int()
  let mut gmax = gmin
  let mut bmin = first.b.to_int()
  let mut bmax = bmin
  for i in 1..<samples.length() {
    let s = samples[i]
    let r = s.r.to_int()
    let g = s.g.to_int()
    let b = s.b.to_int()
    if r < rmin {
      rmin = r
    }
    if r > rmax {
      rmax = r
    }
    if g < gmin {
      gmin = g
    }
    if g > gmax {
      gmax = g
    }
    if b < bmin {
      bmin = b
    }
    if b > bmax {
      bmax = b
    }
  }
  (rmax - rmin, gmax - gmin, bmax - bmin)
}

///|
fn ColorBox::max_range(self : ColorBox) -> Int32 {
  let (r, g, b) = box_ranges(self)
  if r >= g && r >= b {
    r
  } else if g >= b {
    g
  } else {
    b
  }
}

///|
fn box_channel_value(c : @color.RGBA, channel : Int32) -> Int32 {
  if channel == 0 {
    c.r.to_int()
  } else if channel == 1 {
    c.g.to_int()
  } else {
    c.b.to_int()
  }
}

///|
fn split_box(box : ColorBox) -> (ColorBox, ColorBox)? {
  let samples = box.samples
  if samples.length() < 2 {
    return None
  }
  let (rr, gr, br) = box_ranges(box)
  let channel = if rr >= gr && rr >= br { 0 } else if gr >= br { 1 } else { 2 }
  let max_range = if channel == 0 { rr } else if channel == 1 { gr } else { br }
  if max_range == 0 {
    return None
  }
  samples.sort_by((a, b) => {
    let va = box_channel_value(a, channel)
    let vb = box_channel_value(b, channel)
    if va != vb {
      va.compare(vb)
    } else {
      let ka = (a.r.to_int() << 16) | (a.g.to_int() << 8) | a.b.to_int()
      let kb = (b.r.to_int() << 16) | (b.g.to_int() << 8) | b.b.to_int()
      ka.compare(kb)
    }
  })
  let mid = samples.length() / 2
  let left : Array[@color.RGBA] = Array(capacity=mid)
  let right : Array[@color.RGBA] = Array(capacity=samples.length() - mid)
  for i in 0..<samples.length() {
    if i < mid {
      left.push(samples[i])
    } else {
      right.push(samples[i])
    }
  }
  Some(({ samples: left, }, { samples: right, }))
}

///|
fn palette_has_rgb(
  colors : Array[&@color.Color],
  r : Byte,
  g : Byte,
  b : Byte,
) -> Bool {
  for c in colors {
    let c1 = @color.RGBA::from(c)
    if c1.r == r && c1.g == g && c1.b == b {
      return true
    }
  }
  false
}

///|
/// Build an adaptive palette with deterministic median-cut over RGB space.
/// Pixels with `a == 0` are ignored. When `reserve_transparent` is true, at
/// most `max_colors - 1` opaque colors are allocated and `RGBA(0,0,0,0)` is
/// appended as the last entry, whose index is returned. Otherwise the
/// returned transparent index is -1.
pub fn build_palette(
  samples : Array[@color.RGBA],
  max_colors : Int32,
  reserve_transparent? : Bool,
) -> (@color.Palette, Int32) {
  let reserve = match reserve_transparent {
    Some(true) => true
    _ => false
  }
  let cap = if max_colors < 1 {
    1
  } else if max_colors > 256 {
    256
  } else {
    max_colors
  }
  let target_opaque = if reserve {
    if cap > 1 {
      cap - 1
    } else {
      0
    }
  } else {
    cap
  }
  let opaque_samples : Array[@color.RGBA] = []
  for s in samples {
    if s.a != 0 {
      opaque_samples.push(s)
    }
  }
  let colors : Array[&@color.Color] = []
  if target_opaque > 0 && opaque_samples.length() > 0 {
    let boxes : Array[ColorBox] = [{ samples: opaque_samples, }]
    while boxes.length() < target_opaque {
      let mut best_idx = -1
      let mut best_range = 0
      let mut best_count = 0
      for i in 0..<boxes.length() {
        let r = boxes[i].max_range()
        let count = boxes[i].samples.length()
        if r > 0 && (r > best_range || (r == best_range && count > best_count)) {
          best_idx = i
          best_range = r
          best_count = count
        }
      }
      if best_idx < 0 {
        break
      }
      match split_box(boxes[best_idx]) {
        Some((left, right)) => {
          boxes[best_idx] = left
          boxes.push(right)
        }
        None => break
      }
    }
    for box in boxes {
      let n = box.samples.length()
      let mut sr = 0
      let mut sg = 0
      let mut sb = 0
      for s in box.samples {
        sr += s.r.to_int()
        sg += s.g.to_int()
        sb += s.b.to_int()
      }
      let r = ((sr + n / 2) / n).to_byte()
      let g = ((sg + n / 2) / n).to_byte()
      let b = ((sb + n / 2) / n).to_byte()
      if !palette_has_rgb(colors, r, g, b) {
        colors.push(@color.RGBA::new(r, g, b, 255))
      }
    }
  } else if target_opaque > 0 && !reserve {
    colors.push(@color.RGBA::new(0, 0, 0, 255))
  }
  let mut transparent_index = -1
  if reserve {
    transparent_index = colors.length()
    colors.push(@color.RGBA::new(0, 0, 0, 0))
  } else if colors.length() == 0 {
    colors.push(@color.RGBA::new(0, 0, 0, 255))
  }
  (@color.Palette::from(colors), transparent_index)
}

///|
/// Quantize an `@image.RGBA` frame to `@image.Paletted` using `palette`.
/// Pixels with `a == 0` map to `transparent_index` when it is >= 0; opaque
/// pixels never map to `transparent_index` or to any alpha==0 palette entry.
pub fn quantize_rgba(
  src : @image.RGBA,
  palette : @color.Palette,
  transparent_index? : Int32,
) -> @image.Paletted {
  let ti = match transparent_index {
    Some(v) => v
    None => -1
  }
  let rect = src.rect
  let dx = rect.dx()
  let dy = rect.dy()
  if dx <= 0 || dy <= 0 {
    return @image.Paletted::{
      pix: @io.Slice::new([]),
      stride: 0,
      rect,
      palette,
    }
  }
  let plen = palette.length()
  let cand_idx : FixedArray[Int32] = FixedArray::make(256, 0)
  let cand_r : FixedArray[Int32] = FixedArray::make(256, 0)
  let cand_g : FixedArray[Int32] = FixedArray::make(256, 0)
  let cand_b : FixedArray[Int32] = FixedArray::make(256, 0)
  let mut cand_n = 0
  for i in 0..<plen {
    if i == ti {
      continue
    }
    let c = @color.RGBA::from(palette.0[i])
    if c.a == 0 {
      continue
    }
    if cand_n < 256 {
      cand_idx[cand_n] = i
      cand_r[cand_n] = c.r.to_int()
      cand_g[cand_n] = c.g.to_int()
      cand_b[cand_n] = c.b.to_int()
      cand_n += 1
    }
  }
  if cand_n == 0 {
    for i in 0..<plen {
      if i == ti {
        continue
      }
      let c = @color.RGBA::from(palette.0[i])
      if cand_n < 256 {
        cand_idx[cand_n] = i
        cand_r[cand_n] = c.r.to_int()
        cand_g[cand_n] = c.g.to_int()
        cand_b[cand_n] = c.b.to_int()
        cand_n += 1
      }
    }
  }
  let keys : FixedArray[Int32] = FixedArray::make(65536, -1)
  let vals : FixedArray[Int32] = FixedArray::make(65536, 0)
  let mut inserted = 0
  let out : Array[Byte] = Array::make(dx * dy, b'\x00')
  let pix = src.pix
  let stride = src.stride
  for y in 0..<dy {
    let srow = y * stride
    let drow = y * dx
    for x in 0..<dx {
      let off = srow + x * 4
      let r = pix[off + 0].to_int()
      let g = pix[off + 1].to_int()
      let b = pix[off + 2].to_int()
      let a = pix[off + 3].to_int()
      if a == 0 && ti >= 0 {
        out[drow + x] = ti.to_byte()
        continue
      }
      let key = (r << 16) | (g << 8) | b
      let hash = ((key ^ (key >> 16)) * 97) & 0xffff
      let mut h = hash
      let mut found = -1
      while keys[h] != -1 {
        if keys[h] == key {
          found = vals[h]
          break
        }
        h = (h + 1) & 0xffff
      }
      if found < 0 {
        if cand_n == 0 {
          found = 0
        } else {
          let mut best = 0
          let mut best_dist = 0x7fffffff
          for ci in 0..<cand_n {
            let dr = r - cand_r[ci]
            let dg = g - cand_g[ci]
            let db = b - cand_b[ci]
            let dist = dr * dr + dg * dg + db * db
            if dist < best_dist {
              best_dist = dist
              best = ci
            }
          }
          found = cand_idx[best]
        }
        if inserted < 48000 {
          keys[h] = key
          vals[h] = found
          inserted += 1
        }
      }
      out[drow + x] = found.to_byte()
    }
  }
  @image.Paletted::{ pix: @io.Slice::new(out), stride: dx, rect, palette, }
}

///|
/// Compute a tight transparency-diff overlay from `prev` to `cur`. The result
/// covers the minimal bounding rectangle of changed pixels (intersected with
/// `mask_rect` if given). Unchanged pixels inside the box are set to
/// `transparent_index`. If nothing changed, a 1x1 transparent frame at (0, 0)
/// is returned.
pub fn diff_frame(
  prev : @image.Paletted,
  cur : @image.Paletted,
  transparent_index : Byte,
  mask_rect? : @image.Rectangle,
) -> @image.Paletted {
  let cb = cur.bounds()
  let scan = match mask_rect {
    Some(m) => cb.intersect(m)
    None => cb
  }
  let mut min_x = 0
  let mut min_y = 0
  let mut max_x = -1
  let mut max_y = -1
  let mut found = false
  for y in scan.min.y..<scan.max.y {
    for x in scan.min.x..<scan.max.x {
      let ci = cur.color_index_at(x, y)
      let pi = prev.color_index_at(x, y)
      if ci != pi {
        if !found {
          min_x = x
          max_x = x
          min_y = y
          max_y = y
          found = true
        } else {
          if x < min_x {
            min_x = x
          }
          if x > max_x {
            max_x = x
          }
          if y < min_y {
            min_y = y
          }
          if y > max_y {
            max_y = y
          }
        }
      }
    }
  }
  if !found {
    let pix : Array[Byte] = [transparent_index]
    return @image.Paletted::{
      pix: @io.Slice::new(pix),
      stride: 1,
      rect: @image.rect(0, 0, 1, 1),
      palette: cur.palette,
    }
  }
  let w = max_x - min_x + 1
  let h = max_y - min_y + 1
  let out : Array[Byte] = Array::make(w * h, transparent_index)
  for y in min_y..<(max_y + 1) {
    for x in min_x..<(max_x + 1) {
      let ci = cur.color_index_at(x, y)
      let pi = prev.color_index_at(x, y)
      if ci != pi {
        out[(y - min_y) * w + (x - min_x)] = ci
      }
    }
  }
  @image.Paletted::{
    pix: @io.Slice::new(out),
    stride: w,
    rect: @image.rect(min_x, min_y, max_x + 1, max_y + 1),
    palette: cur.palette,
  }
}
