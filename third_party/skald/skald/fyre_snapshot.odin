package skald

import "core:mem"
import vk "vendor:vulkan"

// render_view_snapshot_rgba renders a declarative View (including queued overlays)
// into a fixed logical `w x h` offscreen RGBA8 sRGB image cleared to `clear`,
// returning a caller-owned RGBA8 slice suitable for PNG capture / visual verification.
render_view_snapshot_rgba :: proc(
	r: ^Renderer,
	v: View,
	w, h: int,
	clear: Color,
	scale: f32 = 1.0,
) -> (rgba: []u8, out_w, out_h: int, ok: bool) {
	if r == nil || r.cur == nil || w <= 0 || h <= 0 { return }
	s := scale if scale > 0 else f32(1.0)
	pw := max(1, int(f32(w) * s + 0.5))
	ph := max(1, int(f32(h) * s + 0.5))

	prev_fb := r.fb_size
	prev_fb_px := r.fb_size_px
	prev_scale := r.scale
	prev_alpha := r.alpha_multiplier
	defer {
		r.fb_size = prev_fb
		r.fb_size_px = prev_fb_px
		r.scale = prev_scale
		r.alpha_multiplier = prev_alpha
	}

	r.fb_size          = {u32(w), u32(h)}
	r.fb_size_px       = {u32(pw), u32(ph)}
	r.scale            = s
	r.alpha_multiplier = 1
	r.overlays         = make([dynamic]Overlay_Entry, context.temp_allocator)
	r.wrap_cache       = make(map[Wrap_Key][]string, allocator = context.temp_allocator)
	batch_reset(&r.batch)
	append(&r.batch.ranges, Batch_Range{
		clip        = rect_to_scissor({0, 0, f32(w), f32(h)}, r.fb_size_px, r.scale),
		index_start = 0,
	})
	render_view(r, v, {0, 0}, {f32(w), f32(h)})
	render_overlays(r)

	if len(r.batch.indices) == 0 { return }

	if text_upload_dirty(&r.text, r) {
		targets_rebuild_descriptors(r, &r.pipeline, r.text.atlas_view)
	}

	vbytes := vk.DeviceSize(len(r.batch.vertices) * size_of(Vertex))
	ibytes := vk.DeviceSize(len(r.batch.indices) * size_of(u32))
	vbuf, vmem := vk_make_buffer(r, vbytes, {.VERTEX_BUFFER}, {.HOST_VISIBLE, .HOST_COHERENT})
	ibuf, imem := vk_make_buffer(r, ibytes, {.INDEX_BUFFER},  {.HOST_VISIBLE, .HOST_COHERENT})
	defer {
		vk.DestroyBuffer(r.device, vbuf, nil); vk.FreeMemory(r.device, vmem, nil)
		vk.DestroyBuffer(r.device, ibuf, nil); vk.FreeMemory(r.device, imem, nil)
	}
	{
		p: rawptr
		vk.MapMemory(r.device, vmem, 0, vbytes, {}, &p)
		mem.copy(p, raw_data(r.batch.vertices), int(vbytes))
		vk.UnmapMemory(r.device, vmem)
		vk.MapMemory(r.device, imem, 0, ibytes, {}, &p)
		mem.copy(p, raw_data(r.batch.indices), int(ibytes))
		vk.UnmapMemory(r.device, imem)
	}

	img: vk.Image; imgmem: vk.DeviceMemory; iview: vk.ImageView
	if !offscreen_image(r, pw, ph, &img, &imgmem, &iview) { return }
	defer {
		vk.DestroyImageView(r.device, iview, nil)
		vk.DestroyImage(r.device, img, nil)
		vk.FreeMemory(r.device, imgmem, nil)
	}
	rbytes := vk.DeviceSize(pw * ph * 4)
	rbuf, rmem := vk_make_buffer(r, rbytes, {.TRANSFER_DST}, {.HOST_VISIBLE, .HOST_COHERENT})
	defer { vk.DestroyBuffer(r.device, rbuf, nil); vk.FreeMemory(r.device, rmem, nil) }

	cb := vk_begin_one_shot(r)
	sub_range := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	vk_image_barrier(cb, img, sub_range, {}, {.COLOR_ATTACHMENT_WRITE},
		.UNDEFINED, .COLOR_ATTACHMENT_OPTIMAL, {.TOP_OF_PIPE}, {.COLOR_ATTACHMENT_OUTPUT})

	attach := vk.RenderingAttachmentInfo{
		sType = .RENDERING_ATTACHMENT_INFO,
		imageView = iview,
		imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
		loadOp = .CLEAR,
		storeOp = .STORE,
		clearValue = vk.ClearValue{color = {float32 = {clear[0], clear[1], clear[2], clear[3]}}},
	}
	ri := vk.RenderingInfo{
		sType = .RENDERING_INFO,
		renderArea = {extent = {u32(pw), u32(ph)}},
		layerCount = 1,
		colorAttachmentCount = 1,
		pColorAttachments = &attach,
	}
	vk.CmdBeginRendering(cb, &ri)

	vp := vk.Viewport{x = 0, y = f32(ph), width = f32(pw), height = -f32(ph), minDepth = 0, maxDepth = 1}
	vk.CmdSetViewport(cb, 0, 1, &vp)
	vk.CmdBindPipeline(cb, .GRAPHICS, r.pipeline.pipeline)
	uni := Uniforms{fb_size = {f32(w), f32(h)}}
	vk.CmdPushConstants(cb, r.pipeline.pipe_layout, {.VERTEX}, 0, size_of(Uniforms), &uni)

	off: vk.DeviceSize = 0
	vbuf_mut := vbuf
	vk.CmdBindVertexBuffers(cb, 0, 1, &vbuf_mut, &off)
	vk.CmdBindIndexBuffer(cb, ibuf, 0, .UINT32)

	total := u32(len(r.batch.indices))
	last_ds: vk.DescriptorSet = 0
	for rng, i in r.batch.ranges {
		end := total if i == len(r.batch.ranges) - 1 else r.batch.ranges[i + 1].index_start
		count := end - rng.index_start
		if count == 0 { continue }
		if rng.clip[2] == 0 || rng.clip[3] == 0 { continue }
		ds := rng.bind_group
		if ds == 0 { ds = r.dset }
		if ds != last_ds {
			ds_mut := ds
			vk.CmdBindDescriptorSets(cb, .GRAPHICS, r.pipeline.pipe_layout, 0, 1, &ds_mut, 0, nil)
			last_ds = ds
		}
		sc := vk.Rect2D{offset = {i32(rng.clip[0]), i32(rng.clip[1])}, extent = {rng.clip[2], rng.clip[3]}}
		vk.CmdSetScissor(cb, 0, 1, &sc)
		vk.CmdDrawIndexed(cb, count, 1, rng.index_start, 0, 0)
	}

	vk.CmdEndRendering(cb)
	vk_image_barrier(cb, img, sub_range, {.COLOR_ATTACHMENT_WRITE}, {.TRANSFER_READ},
		.COLOR_ATTACHMENT_OPTIMAL, .TRANSFER_SRC_OPTIMAL, {.COLOR_ATTACHMENT_OUTPUT}, {.TRANSFER})
	region := vk.BufferImageCopy{
		imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
		imageExtent      = {u32(pw), u32(ph), 1},
	}
	vk.CmdCopyImageToBuffer(cb, img, .TRANSFER_SRC_OPTIMAL, rbuf, 1, &region)
	vk_end_one_shot(r, cb)

	raw := make([]u8, int(rbytes))
	p: rawptr
	vk.MapMemory(r.device, rmem, 0, rbytes, {}, &p)
	mem.copy(raw_data(raw), p, int(rbytes))
	vk.UnmapMemory(r.device, rmem)

	// Convert swapchain BGRA8 -> RGBA8 if swapchain format is BGRA.
	if r.swap_format == .B8G8R8A8_SRGB || r.swap_format == .B8G8R8A8_UNORM {
		for idx := 0; idx + 3 < len(raw); idx += 4 {
			raw[idx], raw[idx + 2] = raw[idx + 2], raw[idx]
		}
	}
	return raw, pw, ph, true
}
