// GIF89a encoder.

///|
/// Disposal method: do not dispose (leave the canvas as-is).
pub let disposal_none : Byte = b'\x01'

///|
/// Disposal method: restore the frame area to the background color.
pub let disposal_background : Byte = b'\x02'

///|
/// Disposal method: restore the frame area to the previous frame.
pub let disposal_previous : Byte = b'\x03'

///|
/// Multi-frame GIF89a container (mirrors Go's `image/gif.GIF`).
pub(all) struct GIF {
  /// Successive frames. Each frame may cover a sub-rectangle of the canvas.
  image : Array[@image.Paletted]
  /// Per-frame delay in 100ths of a second (centiseconds).
  delay : Array[Int32]
  /// 0 = loop forever, -1 = play once, >0 = loop N times.
  loop_count : Int32
  /// Optional per-frame disposal method; empty means `disposal_none`.
  disposal : Array[Byte]
  /// Logical screen width, height, and global color model (palette).
  config : @image.Config
  /// Index of the background color in the global color table.
  background_index : Byte
}

///|
/// Single-frame encoding options.
pub(all) struct Options {
  /// Maximum palette colors, clamped to 1..=256 (default 256).
  num_colors : Int32
}

///|
/// Create options with `num_colors` clamped to 1..=256 (default 256).
pub fn Options::new(num_colors? : Int32) -> Options {
  let n = match num_colors {
    Some(v) => if v < 1 { 1 } else if v > 256 { 256 } else { v }
    None => 256
  }
  { num_colors: n, }
}

///|
fn gif_error(msg : String) -> @io.IOError {
  @io.IOError("gif: \{msg}")
}

///|
fn push_u16_le(out : Array[Byte], v : Int32) -> Unit {
  out.push((v & 0xff).to_byte())
  out.push(((v >> 8) & 0xff).to_byte())
}

///|
fn write_all_bytes(w : &@io.Writer, data : Array[Byte]) -> @io.IOError? {
  let slice = @io.Slice::new(data)
  let mut off = 0
  while off < slice.length() {
    let (n, err) = w.write(slice[off:])
    if err != None {
      return err
    }
    if n <= 0 {
      return Some(gif_error("short write"))
    }
    off += n
  }
  None
}

///|
fn table_bits(len : Int32) -> Int32 {
  let mut n = 0
  while 1 << (n + 1) < len {
    n += 1
  }
  n
}

///|
fn lzw_min_code_size(palette_len : Int32) -> Int32 {
  let mut mcs = 2
  while 1 << mcs < palette_len {
    mcs += 1
  }
  mcs
}

///|
fn palette_first_transparent(p : @color.Palette) -> Int32 {
  for i in 0..<p.length() {
    let c = @color.RGBA::from(p.0[i])
    if c.a == 0 {
      return i
    }
  }
  -1
}

///|
fn palette_push_rgb(
  out : Array[Byte],
  p : @color.Palette,
  entries : Int32,
) -> Unit {
  for i in 0..<entries {
    if i < p.length() {
      let c = @color.RGBA::from(p.0[i])
      out.push(c.r)
      out.push(c.g)
      out.push(c.b)
    } else {
      out.push(b'\x00')
      out.push(b'\x00')
      out.push(b'\x00')
    }
  }
}

///|
fn palettes_same_rgb(a : @color.Palette, b : @color.Palette) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    let ca = @color.RGBA::from(a.0[i])
    let cb = @color.RGBA::from(b.0[i])
    if ca.r != cb.r || ca.g != cb.g || ca.b != cb.b {
      return false
    }
  }
  true
}

///|
fn append_frame_bytes(
  out : Array[Byte],
  gct : @color.Palette,
  pm : @image.Paletted,
  delay : Int32,
  disposal : Byte,
) -> @io.IOError? {
  if pm.palette.length() == 0 || pm.palette.length() > 256 {
    return Some(gif_error("bad palette length"))
  }
  let b = pm.rect
  if b.min.x < 0 ||
    b.min.y < 0 ||
    b.dx() <= 0 ||
    b.dy() <= 0 ||
    b.max.x > 65535 ||
    b.max.y > 65535 {
    return Some(gif_error("invalid frame bounds"))
  }
  let transparent_index = palette_first_transparent(pm.palette)
  out.push(b'\x21')
  out.push(b'\xf9')
  out.push(b'\x04')
  let mut flags = (disposal.to_int() & 7) << 2
  if transparent_index >= 0 {
    flags = flags | 1
  }
  out.push(flags.to_byte())
  push_u16_le(out, delay & 0xffff)
  out.push(
    if transparent_index >= 0 {
      transparent_index.to_byte()
    } else {
      b'\x00'
    },
  )
  out.push(b'\x00')
  out.push(b'\x2c')
  push_u16_le(out, b.min.x)
  push_u16_le(out, b.min.y)
  push_u16_le(out, b.dx())
  push_u16_le(out, b.dy())
  let use_gct = palettes_same_rgb(pm.palette, gct)
  if use_gct {
    out.push(b'\x00')
  } else {
    let bits = table_bits(pm.palette.length())
    out.push((0x80 | bits).to_byte())
    palette_push_rgb(out, pm.palette, 1 << (bits + 1))
  }
  let mcs = lzw_min_code_size(pm.palette.length())
  out.push(mcs.to_byte())
  let w = b.dx()
  let h = b.dy()
  let indices : Array[Byte] = Array(capacity=w * h)
  let stride = pm.stride
  let pix = pm.pix
  for y in 0..<h {
    let row = y * stride
    for x in 0..<w {
      indices.push(pix[row + x])
    }
  }
  let data = lzw_encode(indices, mcs)
  for i in 0..<data.length() {
    out.push(data[i])
  }
  None
}

///|
/// Encode a multi-frame GIF89a animation to `w`. Returns a `Some(IOError)` on
/// invalid input or a write failure (never panics).
pub fn encode_all(w : &@io.Writer, g : GIF) -> @io.IOError? {
  if g.image.length() == 0 {
    return Some(gif_error("must provide at least one image"))
  }
  if g.delay.length() != g.image.length() {
    return Some(gif_error("mismatched image and delay lengths"))
  }
  if g.disposal.length() != 0 && g.disposal.length() != g.image.length() {
    return Some(gif_error("mismatched image and disposal lengths"))
  }
  let width = g.config.width
  let height = g.config.height
  if width <= 0 || height <= 0 || width > 65535 || height > 65535 {
    return Some(gif_error("invalid image size: \{width}x\{height}"))
  }
  let gct = match g.config.color_model.get_palette() {
    Some(p) if p.length() > 0 && p.length() <= 256 => p
    _ => return Some(gif_error("invalid or empty palette"))
  }
  for i in 0..<g.image.length() {
    let pm = g.image[i]
    if pm.palette.length() == 0 || pm.palette.length() > 256 {
      return Some(gif_error("bad palette length"))
    }
    let b = pm.rect
    if b.min.x < 0 ||
      b.min.y < 0 ||
      b.dx() <= 0 ||
      b.dy() <= 0 ||
      b.max.x > width ||
      b.max.y > height {
      return Some(gif_error("image block is out of bounds"))
    }
    if g.delay[i] < 0 || g.delay[i] > 65535 {
      return Some(gif_error("invalid delay"))
    }
  }
  let out : Array[Byte] = []
  for c in [b'G', b'I', b'F', b'8', b'9', b'a'] {
    out.push(c)
  }
  push_u16_le(out, width)
  push_u16_le(out, height)
  let gct_bits = table_bits(gct.length())
  out.push((0x80 | gct_bits).to_byte())
  out.push(g.background_index)
  out.push(b'\x00')
  palette_push_rgb(out, gct, 1 << (gct_bits + 1))
  if g.loop_count >= 0 {
    out.push(b'\x21')
    out.push(b'\xff')
    out.push(b'\x0b')
    for c in [b'N', b'E', b'T', b'S', b'C', b'A', b'P', b'E', b'2', b'.', b'0'] {
      out.push(c)
    }
    out.push(b'\x03')
    out.push(b'\x01')
    push_u16_le(out, g.loop_count & 0xffff)
    out.push(b'\x00')
  }
  for i in 0..<g.image.length() {
    let disposal = if g.disposal.length() == 0 {
      disposal_none
    } else {
      g.disposal[i]
    }
    match append_frame_bytes(out, gct, g.image[i], g.delay[i], disposal) {
      Some(e) => return Some(e)
      None => ()
    }
  }
  out.push(b'\x3b')
  write_all_bytes(w, out)
}

///|
fn rgba_from_image(m : &@image.Image, dx : Int32, dy : Int32) -> @image.RGBA {
  let b = m.bounds()
  let img = @image.RGBA::new(@image.rect(0, 0, dx, dy)) catch {
    _ => abort("invalid image size")
  }
  for y in 0..<dy {
    for x in 0..<dx {
      let c = @color.NRGBA::from(m.at(b.min.x + x, b.min.y + y))
      img.set_rgba(x, y, @color.RGBA::new(c.r, c.g, c.b, c.a))
    }
  }
  img
}

///|
fn paletted_from_image(
  m : &@image.Image,
  dx : Int32,
  dy : Int32,
  palette : @color.Palette,
) -> @image.Paletted {
  let b = m.bounds()
  let img = @image.Paletted::new(@image.rect(0, 0, dx, dy), palette) catch {
    _ => abort("invalid image size")
  }
  for y in 0..<dy {
    for x in 0..<dx {
      img.set_color_index(x, y, m.color_index_at(b.min.x + x, b.min.y + y))
    }
  }
  img
}

///|
/// Encode a single image as a 1-frame GIF89a to `w`. Returns `Some(IOError)`
/// on invalid input or a write failure.
pub fn encode(w : &@io.Writer, m : &@image.Image, o? : Options) -> @io.IOError? {
  let opts = match o {
    Some(v) => v
    None => Options::new()
  }
  let b = m.bounds()
  let dx = b.dx()
  let dy = b.dy()
  if dx <= 0 || dy <= 0 || dx > 65535 || dy > 65535 {
    return Some(gif_error("invalid image size: \{dx}x\{dy}"))
  }
  let mut palette = @color.Palette::new_empty()
  let mut frame = @image.Paletted::new_empty()
  let mut have_frame = false
  if m.color_model().name() == "Paletted" {
    match m.color_model().get_palette() {
      Some(p) if p.length() > 0 &&
        p.length() <= opts.num_colors &&
        p.length() <= 256 => {
        palette = p
        frame = paletted_from_image(m, dx, dy, p)
        have_frame = true
      }
      _ => ()
    }
  }
  if !have_frame {
    let rgba = rgba_from_image(m, dx, dy)
    let samples : Array[@color.RGBA] = Array(capacity=dx * dy)
    let mut has_transparent = false
    for i = 0; i < dx * dy; i = i + 1 {
      let off = i * 4
      let c = @color.RGBA::new(
        rgba.pix[off + 0],
        rgba.pix[off + 1],
        rgba.pix[off + 2],
        rgba.pix[off + 3],
      )
      if c.a == 0 {
        has_transparent = true
      }
      samples.push(c)
    }
    let built = build_palette(
      samples,
      opts.num_colors,
      reserve_transparent=has_transparent,
    )
    palette = built.0
    let transparent_index = built.1
    frame = quantize_rgba(rgba, palette, transparent_index~)
  }
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: dx, height: dy, },
    background_index: 0,
  }
  encode_all(w, g)
}
