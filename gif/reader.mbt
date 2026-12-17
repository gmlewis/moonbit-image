// GIF87a/GIF89a decoder.

///|
fn gif_format_error(msg : String) -> @io.IOError {
  @io.IOError("gif: invalid format: \{msg}")
}

///|
priv struct GifParser {
  data : @io.Slice[Byte]
  mut pos : Int32
}

///|
fn GifParser::new(data : @io.Slice[Byte]) -> GifParser {
  { data, pos: 0, }
}

///|
fn GifParser::at_end(self : GifParser) -> Bool {
  self.pos >= self.data.length()
}

///|
fn GifParser::read_byte(self : GifParser) -> Byte? {
  if self.pos >= self.data.length() {
    return None
  }
  let b = self.data[self.pos]
  self.pos += 1
  Some(b)
}

///|
fn GifParser::read_exact(self : GifParser, n : Int32) -> Array[Byte]? {
  if n < 0 || self.pos + n > self.data.length() {
    return None
  }
  let out = Array::make(n, b'\x00')
  for i in 0..<n {
    out[i] = self.data[self.pos + i]
  }
  self.pos += n
  Some(out)
}

///|
fn GifParser::skip(self : GifParser, n : Int32) -> Bool {
  if n < 0 || self.pos + n > self.data.length() {
    return false
  }
  self.pos += n
  true
}

///|
fn le16(b : Array[Byte], off : Int32) -> Int32 {
  b[off].to_int() | (b[off + 1].to_int() << 8)
}

///|
fn is_gif_header(b : Array[Byte]) -> Bool {
  b.length() >= 6 &&
  b[0] == b'G' &&
  b[1] == b'I' &&
  b[2] == b'F' &&
  b[3] == b'8' &&
  (b[4] == b'7' || b[4] == b'9') &&
  b[5] == b'a'
}

///|
fn parse_color_table(
  p : GifParser,
  fields : Byte,
) -> (@color.Palette, @io.IOError?) {
  let n = 1 << ((fields.to_int() & 7) + 1)
  match p.read_exact(3 * n) {
    None =>
      (
        @color.Palette::new_empty(),
        Some(gif_format_error("truncated color table")),
      )
    Some(bytes) => {
      let colors : Array[&@color.Color] = Array(capacity=n)
      for i in 0..<n {
        let off = 3 * i
        colors.push(
          @color.RGBA::new(bytes[off], bytes[off + 1], bytes[off + 2], 255),
        )
      }
      (@color.Palette::from(colors), None)
    }
  }
}

///|
fn clone_palette_with_transparent(
  palette : @color.Palette,
  ti : Int32,
) -> @color.Palette {
  let n = palette.length()
  let size = if ti + 1 > n { ti + 1 } else { n }
  let colors : Array[&@color.Color] = Array(capacity=size)
  for i in 0..<size {
    if i == ti {
      colors.push(@color.RGBA::new(0, 0, 0, 0))
    } else if i < n {
      colors.push(palette.0[i])
    } else {
      colors.push(@color.RGBA::new(0, 0, 0, 0))
    }
  }
  @color.Palette::from(colors)
}

///|
fn skip_sub_blocks(p : GifParser) -> @io.IOError? {
  while true {
    let len_byte = match p.read_byte() {
      Some(b) => b
      None => return Some(gif_format_error("truncated sub-blocks"))
    }
    let n = len_byte.to_int()
    if n == 0 {
      return None
    }
    if !p.skip(n) {
      return Some(gif_format_error("truncated sub-block data"))
    }
  }
  None
}

///|
fn read_sub_blocks(p : GifParser) -> (Array[Byte]?, @io.IOError?) {
  let data : Array[Byte] = []
  while true {
    let len_byte = match p.read_byte() {
      Some(b) => b
      None => return (None, Some(gif_format_error("truncated image data")))
    }
    let n = len_byte.to_int()
    if n == 0 {
      return (Some(data), None)
    }
    match p.read_exact(n) {
      None => return (None, Some(gif_format_error("truncated image data")))
      Some(chunk) =>
        for i in 0..<n {
          data.push(chunk[i])
        }
    }
  }
  (Some(data), None)
}

///|
fn bytes_equal_string(bytes : Array[Byte], s : String) -> Bool {
  if bytes.length() != s.length() {
    return false
  }
  for i in 0..<bytes.length() {
    if bytes[i].to_int() != s[i].to_int() {
      return false
    }
  }
  true
}

///|
fn uninterlace(pix : Array[Byte], w : Int32, h : Int32) -> Array[Byte] {
  let out = Array::make(w * h, b'\x00')
  let starts = [0, 4, 2, 1]
  let skips = [8, 8, 4, 2]
  let mut offset = 0
  for pass in 0..<4 {
    let start = starts[pass]
    let skip = skips[pass]
    let mut dst_row = start
    while dst_row < h {
      let src_off = offset * w
      let dst_off = dst_row * w
      for x in 0..<w {
        out[dst_off + x] = pix[src_off + x]
      }
      offset += 1
      dst_row += skip
    }
  }
  out
}

///|
priv struct DecodeState {
  mut width : Int32
  mut height : Int32
  mut loop_count : Int32
  mut delay_time : Int32
  mut background_index : Byte
  mut disposal_method : Byte
  mut transparent_index : Int32
  mut has_transparent : Bool
  mut gct : @color.Palette
  delay : Array[Int32]
  disposal : Array[Byte]
  images : Array[@image.Paletted]
}

///|
fn DecodeState::new() -> DecodeState {
  {
    width: 0,
    height: 0,
    loop_count: -1,
    delay_time: 0,
    background_index: b'\x00',
    disposal_method: b'\x00',
    transparent_index: 0,
    has_transparent: false,
    gct: @color.Palette::new_empty(),
    delay: [],
    disposal: [],
    images: [],
  }
}

///|
fn DecodeState::parse_header(self : DecodeState, p : GifParser) -> @io.IOError? {
  let b = match p.read_exact(13) {
    Some(v) => v
    None => return Some(gif_format_error("truncated header"))
  }
  if !is_gif_header(b) {
    return Some(gif_format_error("not a GIF"))
  }
  self.width = le16(b, 6)
  self.height = le16(b, 8)
  if self.width <= 0 || self.height <= 0 {
    return Some(gif_format_error("invalid dimensions"))
  }
  let fields = b[10]
  self.background_index = b[11]
  if (fields.to_int() & 0x80) != 0 {
    match parse_color_table(p, fields) {
      (pal, None) => self.gct = pal
      (_, err) => return err
    }
  } else {
    self.gct = @color.Palette::new_empty()
  }
  None
}

///|
fn DecodeState::parse_gce(self : DecodeState, p : GifParser) -> @io.IOError? {
  let b = match p.read_exact(6) {
    Some(v) => v
    None => return Some(gif_format_error("truncated graphic control"))
  }
  if b[0].to_int() != 4 {
    return Some(gif_format_error("invalid graphic control block size"))
  }
  let flags = b[1]
  self.disposal_method = ((flags.to_int() >> 2) & 7).to_byte()
  self.delay_time = b[2].to_int() | (b[3].to_int() << 8)
  if (flags.to_int() & 1) != 0 {
    self.transparent_index = b[4].to_int()
    self.has_transparent = true
  } else {
    self.transparent_index = 0
    self.has_transparent = false
  }
  if b[5].to_int() != 0 {
    return Some(gif_format_error("invalid graphic control terminator"))
  }
  None
}

///|
fn DecodeState::parse_application(
  self : DecodeState,
  p : GifParser,
) -> @io.IOError? {
  let size_byte = match p.read_byte() {
    Some(b) => b
    None => return Some(gif_format_error("truncated application extension"))
  }
  let n = size_byte.to_int()
  let id = if n > 0 {
    match p.read_exact(n) {
      Some(v) => v
      None => return Some(gif_format_error("truncated application extension"))
    }
  } else {
    []
  }
  if bytes_equal_string(id, "NETSCAPE2.0") {
    let len_byte = match p.read_byte() {
      Some(b) => b
      None => return Some(gif_format_error("truncated application extension"))
    }
    let l = len_byte.to_int()
    if l > 0 {
      let data = match p.read_exact(l) {
        Some(v) => v
        None => return Some(gif_format_error("truncated application extension"))
      }
      if l == 3 && data[0].to_int() == 1 {
        self.loop_count = data[1].to_int() | (data[2].to_int() << 8)
      }
    }
    if l != 0 {
      match skip_sub_blocks(p) {
        None => ()
        Some(e) => return Some(e)
      }
    }
    None
  } else {
    skip_sub_blocks(p)
  }
}

///|
fn DecodeState::parse_extension(
  self : DecodeState,
  p : GifParser,
) -> @io.IOError? {
  let label = match p.read_byte() {
    Some(b) => b
    None => return Some(gif_format_error("truncated extension"))
  }
  match label.to_int() {
    0xF9 => self.parse_gce(p)
    0xFF => self.parse_application(p)
    0xFE => skip_sub_blocks(p)
    0x01 => {
      // Plain Text extension: fixed header block then data sub-blocks.
      let size_byte = match p.read_byte() {
        Some(b) => b
        None => return Some(gif_format_error("truncated plain text extension"))
      }
      let n = size_byte.to_int()
      if n > 0 && !p.skip(n) {
        return Some(gif_format_error("truncated plain text extension"))
      }
      skip_sub_blocks(p)
    }
    _ => Some(gif_format_error("unknown extension"))
  }
}

///|
fn DecodeState::parse_image(self : DecodeState, p : GifParser) -> @io.IOError? {
  let b = match p.read_exact(9) {
    Some(v) => v
    None => return Some(gif_format_error("truncated image descriptor"))
  }
  let left = le16(b, 0)
  let top = le16(b, 2)
  let w = le16(b, 4)
  let h = le16(b, 6)
  let fields = b[8]
  if w <= 0 || h <= 0 {
    return Some(gif_format_error("invalid frame dimensions"))
  }
  if left + w > self.width || top + h > self.height {
    return Some(gif_format_error("frame bounds larger than image bounds"))
  }
  let use_lct = (fields.to_int() & 0x80) != 0
  let mut palette = if use_lct {
    match parse_color_table(p, fields) {
      (pal, None) => pal
      (_, err) => return err
    }
  } else {
    if self.gct.length() == 0 {
      return Some(gif_format_error("no color table"))
    }
    self.gct
  }
  if self.has_transparent {
    palette = clone_palette_with_transparent(palette, self.transparent_index)
  }
  let mcs_byte = match p.read_byte() {
    Some(v) => v
    None => return Some(gif_format_error("truncated image data"))
  }
  let mcs = mcs_byte.to_int()
  if mcs < 2 || mcs > 8 {
    return Some(gif_format_error("pixel size in decode out of range"))
  }
  let (compressed, err) = read_sub_blocks(p)
  if err != None {
    return err
  }
  let raw = match compressed {
    Some(v) => v
    None => return Some(gif_format_error("truncated image data"))
  }
  let pixels64 = w.to_int64() * h.to_int64()
  if pixels64 > 2147483647L {
    return Some(gif_format_error("image too large"))
  }
  let expected = pixels64.to_int()
  let mut pix = match lzw_decode_raw(raw, mcs, expected) {
    Some(v) => v
    None => return Some(gif_format_error("invalid LZW data"))
  }
  if palette.length() < 256 {
    for i in 0..<pix.length() {
      if pix[i].to_int() >= palette.length() {
        return Some(gif_format_error("invalid pixel value"))
      }
    }
  }
  if (fields.to_int() & 0x40) != 0 {
    pix = uninterlace(pix, w, h)
  }
  let frame = @image.Paletted::{
    pix: @io.Slice::new(pix),
    stride: w,
    rect: @image.rect(left, top, left + w, top + h),
    palette,
  }
  self.images.push(frame)
  self.delay.push(self.delay_time)
  self.disposal.push(self.disposal_method)
  self.delay_time = 0
  self.disposal_method = b'\x00'
  self.has_transparent = false
  self.transparent_index = 0
  None
}

///|
fn DecodeState::result(self : DecodeState) -> GIF {
  let cfg : @image.Config = {
    color_model: self.gct,
    width: self.width,
    height: self.height,
  }
  {
    image: self.images,
    delay: self.delay,
    loop_count: self.loop_count,
    disposal: self.disposal,
    config: cfg,
    background_index: self.background_index,
  }
}

///|
fn empty_gif() -> GIF {
  {
    image: [],
    delay: [],
    loop_count: -1,
    disposal: [],
    config: @image.Config::new_empty(),
    background_index: b'\x00',
  }
}

///|
fn decode_stream(
  data : @io.Slice[Byte],
  keep_all : Bool,
) -> (GIF, @io.IOError?) {
  let p = GifParser::new(data)
  let st = DecodeState::new()
  if st.parse_header(p) is Some(e) {
    return (empty_gif(), Some(e))
  }
  if keep_all {
    while !p.at_end() {
      let marker = match p.read_byte() {
        Some(b) => b
        None => break
      }
      match marker.to_int() {
        0x21 =>
          if st.parse_extension(p) is Some(e) {
            return (empty_gif(), Some(e))
          }
        0x2C =>
          if st.parse_image(p) is Some(e) {
            return (empty_gif(), Some(e))
          }
        0x3B => {
          if st.images.length() == 0 {
            return (empty_gif(), Some(gif_format_error("missing image data")))
          }
          return (st.result(), None)
        }
        _ => return (empty_gif(), Some(gif_format_error("unknown block type")))
      }
    }
    if st.images.length() == 0 {
      return (empty_gif(), Some(gif_format_error("missing image data")))
    }
    return (empty_gif(), Some(gif_format_error("missing trailer")))
  }
  while !p.at_end() {
    let marker = match p.read_byte() {
      Some(b) => b
      None => break
    }
    match marker.to_int() {
      0x21 =>
        if st.parse_extension(p) is Some(e) {
          return (empty_gif(), Some(e))
        }
      0x2C => {
        if st.parse_image(p) is Some(e) {
          return (empty_gif(), Some(e))
        }
        return (st.result(), None)
      }
      0x3B => return (empty_gif(), Some(gif_format_error("missing image data")))
      _ => return (empty_gif(), Some(gif_format_error("unknown block type")))
    }
  }
  (empty_gif(), Some(gif_format_error("missing image data")))
}

///|
/// Decode a GIF87a/GIF89a stream into all frames, delays, disposals, and loop
/// count. Returns a `Some(IOError)` on malformed or truncated input.
pub fn decode_all(r : &@io.Reader) -> (GIF, @io.IOError?) {
  let (data, err) = @io.read_all(r)
  if err != None {
    return (empty_gif(), err)
  }
  decode_stream(data, true)
}

///|
/// Decode the first frame of a GIF stream. Returns `Some(IOError)` on
/// malformed or truncated input.
pub fn decode(r : &@io.Reader) -> (&@image.Image, @io.IOError?) {
  let (data, err) = @io.read_all(r)
  if err != None {
    return (&@image.Image::new_empty(), err)
  }
  let (g, derr) = decode_stream(data, false)
  if derr != None {
    return (&@image.Image::new_empty(), derr)
  }
  if g.image.length() == 0 {
    return (
      &@image.Image::new_empty(),
      Some(gif_format_error("missing image data")),
    )
  }
  let img : &@image.Image = g.image[0]
  (img, None)
}

///|
/// Decode only the header, logical screen dimensions, and global palette.
pub fn decode_config(r : &@io.Reader) -> (@image.Config, @io.IOError?) {
  let hdr = Array::make(13, b'\x00')
  let (_, err) = @io.read_full(r, @io.Slice::new(hdr))
  if err != None {
    return (@image.Config::new_empty(), err)
  }
  if !is_gif_header(hdr) {
    return (@image.Config::new_empty(), Some(gif_format_error("not a GIF")))
  }
  let width = le16(hdr, 6)
  let height = le16(hdr, 8)
  if width <= 0 || height <= 0 {
    return (
      @image.Config::new_empty(),
      Some(gif_format_error("invalid dimensions")),
    )
  }
  let fields = hdr[10]
  let mut palette = @color.Palette::new_empty()
  if (fields.to_int() & 0x80) != 0 {
    let n = 1 << ((fields.to_int() & 7) + 1)
    let ct = Array::make(3 * n, b'\x00')
    let (_, err) = @io.read_full(r, @io.Slice::new(ct))
    if err != None {
      return (@image.Config::new_empty(), err)
    }
    let colors : Array[&@color.Color] = Array(capacity=n)
    for i in 0..<n {
      let off = 3 * i
      colors.push(@color.RGBA::new(ct[off], ct[off + 1], ct[off + 2], 255))
    }
    palette = @color.Palette::from(colors)
  }
  let cfg : @image.Config = { color_model: palette, width, height, }
  (cfg, None)
}
