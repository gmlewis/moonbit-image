///|
fn palette_contains_rgb(
  p : @color.Palette,
  r : Byte,
  g : Byte,
  b : Byte,
) -> Bool {
  for i in 0..<p.length() {
    let c = @color.RGBA::from(p.0[i])
    if c.r == r && c.g == g && c.b == b {
      return true
    }
  }
  false
}

///|
test "build_palette exact solid colors and transparent slot" {
  let samples : Array[@color.RGBA] = [
    @color.RGBA::new(10, 20, 30, 255),
    @color.RGBA::new(200, 10, 40, 255),
    @color.RGBA::new(30, 220, 50, 255),
    @color.RGBA::new(60, 70, 240, 255),
  ]
  let (p, ti) = build_palette(samples, 5, reserve_transparent=true)
  assert_eq(p.length(), 5)
  assert_eq(ti, 4)
  assert_true(palette_contains_rgb(p, 10, 20, 30))
  assert_true(palette_contains_rgb(p, 200, 10, 40))
  assert_true(palette_contains_rgb(p, 30, 220, 50))
  assert_true(palette_contains_rgb(p, 60, 70, 240))
  let last = @color.RGBA::from(p.0[4])
  assert_eq(last.a.to_int(), 0)
  let (p2, ti2) = build_palette(samples, 4, reserve_transparent=false)
  assert_eq(p2.length(), 4)
  assert_eq(ti2, -1)
  assert_true(palette_contains_rgb(p2, 10, 20, 30))
  assert_true(palette_contains_rgb(p2, 200, 10, 40))
  assert_true(palette_contains_rgb(p2, 30, 220, 50))
  assert_true(palette_contains_rgb(p2, 60, 70, 240))
}

///|
test "build_palette gradient deterministic and low error" {
  let w = 256
  let h = 256
  let rgba = @image.RGBA::new(@image.rect(0, 0, w, h)) catch {
    _ => abort("bad rect")
  }
  let samples : Array[@color.RGBA] = Array(capacity=w * h)
  for y in 0..<h {
    for x in 0..<w {
      let c = @color.RGBA::new(
        x.to_byte(),
        y.to_byte(),
        ((x + y) / 2).to_byte(),
        255,
      )
      rgba.set_rgba(x, y, c)
      samples.push(c)
    }
  }
  let (p1, ti1) = build_palette(samples, 128, reserve_transparent=true)
  assert_true(p1.length() <= 128)
  assert_eq(ti1, p1.length() - 1)
  let last = @color.RGBA::from(p1.0[ti1])
  assert_eq(last.a.to_int(), 0)
  let (p2, ti2) = build_palette(samples, 128, reserve_transparent=true)
  assert_eq(ti2, ti1)
  assert_eq(p1.length(), p2.length())
  for i in 0..<p1.length() {
    let a = @color.RGBA::from(p1.0[i])
    let b = @color.RGBA::from(p2.0[i])
    assert_eq(a.r, b.r)
    assert_eq(a.g, b.g)
    assert_eq(a.b, b.b)
    assert_eq(a.a, b.a)
  }
  let q = quantize_rgba(rgba, p1, transparent_index=ti1)
  let mut sum : Double = 0.0
  for y in 0..<h {
    for x in 0..<w {
      let idx = q.color_index_at(x, y).to_int()
      let qc = @color.RGBA::from(p1.0[idx])
      let dr = x - qc.r.to_int()
      let dg = y - qc.g.to_int()
      let db = (x + y) / 2 - qc.b.to_int()
      sum += (dr * dr + dg * dg + db * db).to_double()
    }
  }
  let mean = sum / (w * h).to_double()
  assert_true(mean < 500.0)
}

///|
test "quantize_rgba transparency contract" {
  let colors : Array[&@color.Color] = [
    @color.RGBA::new(255, 0, 0, 255),
    @color.RGBA::new(0, 255, 0, 255),
    @color.RGBA::new(0, 0, 255, 255),
    @color.RGBA::new(0, 0, 0, 0),
  ]
  let palette = @color.Palette::from(colors)
  let src = @image.RGBA::new(@image.rect(0, 0, 5, 1)) catch {
    _ => abort("bad rect")
  }
  src.set_rgba(0, 0, @color.RGBA::new(255, 0, 0, 255))
  src.set_rgba(1, 0, @color.RGBA::new(0, 0, 0, 0))
  src.set_rgba(2, 0, @color.RGBA::new(0, 255, 0, 255))
  src.set_rgba(3, 0, @color.RGBA::new(1, 2, 3, 255))
  src.set_rgba(4, 0, @color.RGBA::new(0, 0, 0, 255))
  let q = quantize_rgba(src, palette, transparent_index=3)
  assert_eq(q.color_index_at(0, 0).to_int(), 0)
  assert_eq(q.color_index_at(1, 0).to_int(), 3)
  assert_eq(q.color_index_at(2, 0).to_int(), 1)
  assert_true(q.color_index_at(3, 0).to_int() != 3)
  assert_true(q.color_index_at(4, 0).to_int() != 3)
}

///|
fn diff_test_frame(p : @color.Palette, fill : Byte) -> @image.Paletted {
  let img = @image.Paletted::new(@image.rect(0, 0, 100, 100), p) catch {
    _ => abort("bad rect")
  }
  for y in 0..<100 {
    for x in 0..<100 {
      img.set_color_index(x, y, fill)
    }
  }
  img
}

///|
test "diff_frame finds tight changed rectangle and masks unchanged" {
  let palette = test_gray_palette(4)
  let prev = diff_test_frame(palette, b'\x00')
  let cur = diff_test_frame(palette, b'\x00')
  for y in 40..<50 {
    for x in 20..<30 {
      cur.set_color_index(x, y, b'\x01')
    }
  }
  let diff = diff_frame(prev, cur, b'\x03')
  assert_true(diff.rect == @image.rect(20, 40, 30, 50))
  for y in 40..<50 {
    for x in 20..<30 {
      assert_eq(diff.color_index_at(x, y).to_int(), 1)
    }
  }
  // Unchanged pixels inside the bounding box become transparent.
  let cur2 = diff_test_frame(palette, b'\x00')
  for y in 40..<50 {
    for x in 20..<30 {
      if (x + y) % 2 == 0 {
        cur2.set_color_index(x, y, b'\x01')
      }
    }
  }
  let diff2 = diff_frame(prev, cur2, b'\x03')
  assert_true(diff2.rect == @image.rect(20, 40, 30, 50))
  for y in 40..<50 {
    for x in 20..<30 {
      let got = diff2.color_index_at(x, y).to_int()
      if (x + y) % 2 == 0 {
        assert_eq(got, 1)
      } else {
        assert_eq(got, 3)
      }
    }
  }
  // No changes yields a 1x1 transparent frame at (0, 0).
  let diff3 = diff_frame(prev, prev, b'\x03')
  assert_true(diff3.rect == @image.rect(0, 0, 1, 1))
  assert_eq(diff3.color_index_at(0, 0).to_int(), 3)
  // Mask rect restricts the change search.
  let cur3 = diff_test_frame(palette, b'\x00')
  cur3.set_color_index(10, 10, b'\x02')
  cur3.set_color_index(60, 60, b'\x02')
  let diff4 = diff_frame(
    prev,
    cur3,
    b'\x03',
    mask_rect=@image.rect(5, 5, 50, 50),
  )
  assert_true(diff4.rect == @image.rect(10, 10, 11, 11))
  assert_eq(diff4.color_index_at(10, 10).to_int(), 2)
}

///|
test "animated moving circle pipeline" {
  let w = 64
  let h = 64
  let n_frames = 10
  let samples : Array[@color.RGBA] = []
  let rgba_frames : Array[@image.RGBA] = []
  for f in 0..<n_frames {
    let img = @image.RGBA::new(@image.rect(0, 0, w, h)) catch {
      _ => abort("bad rect")
    }
    let cx = 10 + f * 4
    let cy = 12 + f * 3
    for y in 0..<h {
      for x in 0..<w {
        let dx = x - cx
        let dy = y - cy
        let inside = dx * dx + dy * dy <= 49
        let c = if inside {
          @color.RGBA::new(
            (60 + f * 20).to_byte(),
            (180 - f * 10).to_byte(),
            40,
            255,
          )
        } else {
          @color.RGBA::new(20, 40, 80, 255)
        }
        img.set_rgba(x, y, c)
        samples.push(c)
      }
    }
    rgba_frames.push(img)
  }
  let (palette, ti) = build_palette(samples, 16, reserve_transparent=true)
  let quantized : Array[@image.Paletted] = []
  for img in rgba_frames {
    quantized.push(quantize_rgba(img, palette, transparent_index=ti))
  }
  let gif_frames : Array[@image.Paletted] = []
  gif_frames.push(quantized[0])
  for i in 1..<n_frames {
    gif_frames.push(diff_frame(quantized[i - 1], quantized[i], ti.to_byte()))
  }
  let g : GIF = {
    image: gif_frames,
    delay: Array::make(n_frames, 10),
    loop_count: 0,
    disposal: [],
    config: { color_model: palette, width: w, height: h, },
    background_index: 0,
  }
  let buf = @io.Buffer::new()
  assert_true(encode_all(buf, g) is None)
  let reader = @io.Buffer::from_slice(@io.Slice::new(buf.to_bytes().to_array()))
  let (decoded, err) = decode_all(reader)
  assert_true(err is None)
  assert_eq(decoded.image.length(), n_frames)
  let canvas : Array[Byte] = Array::make(w * h, ti.to_byte())
  for i in 0..<n_frames {
    let fr = decoded.image[i]
    let r = fr.rect
    for y in r.min.y..<r.max.y {
      for x in r.min.x..<r.max.x {
        let idx = fr.color_index_at(x, y)
        if idx.to_int() != ti {
          canvas[y * w + x] = idx
        }
      }
    }
    for y in 0..<h {
      for x in 0..<w {
        assert_eq(
          canvas[y * w + x].to_int(),
          quantized[i].color_index_at(x, y).to_int(),
        )
      }
    }
  }
}
