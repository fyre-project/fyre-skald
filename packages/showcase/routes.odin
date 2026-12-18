package fyre_showcase

import "core:strings"

Showcase_Route_Info :: struct {
	path:        string,
	index_label: string,
	title:       string,
	group:       string,
	subtitle:    string,
}

BASE_ORIGIN :: "https://skald.fyre.local"

SHOWCASE_ROUTES := [16]Showcase_Route_Info{
	// CORE
	{path = "/counter",        index_label = "01", title = "Counter & Overview",      group = "CORE",            subtitle = "Incremental RenderOp diffs via crane-mock v0.3.0"},
	{path = "/desktop-native", index_label = "02", title = "Desktop Native (Accept)", group = "CORE",            subtitle = "RFC 9110 Accept negotiation & desktop presets"},
	{path = "/vss",            index_label = "03", title = "View Style Sheets",       group = "CORE",            subtitle = "VSS 1.1.0 @layer, @import, @supports, attr(), reset;"},

	// UI CONTROLS
	{path = "/typography",     index_label = "04", title = "Typography & Fonts",      group = "UI CONTROLS",     subtitle = "Inter Variable scale, monospace code, binary SFNT"},
	{path = "/buttons",        index_label = "05", title = "Buttons & Actions",       group = "UI CONTROLS",     subtitle = "Semantic buttons, sanitized Link, ShareLink"},
	{path = "/forms",          index_label = "06", title = "Forms & Controls",        group = "UI CONTROLS",     subtitle = "Strictly unidirectional EditControl + SetControlState"},
	{path = "/indicators",     index_label = "07", title = "Indicators & Feedback",   group = "UI CONTROLS",     subtitle = "Progress, Spinner, Gauge, Badges, Chips, Alerts"},

	// LAYOUT & DATA
	{path = "/layout",         index_label = "08", title = "Layout & Grids",          group = "LAYOUT & DATA",   subtitle = "Col, Row, WrapRow, Grid, Card, Scroll, SplitView"},
	{path = "/collections",    index_label = "09", title = "Lists & Tables",          group = "LAYOUT & DATA",   subtitle = "10,000-row VirtualList, Table, Tree, Tabs, Accordion"},

	// VISUALS & MEDIA
	{path = "/graphics",       index_label = "10", title = "Graphics & Canvas",       group = "VISUALS & MEDIA", subtitle = "VSS §11 Shapes, Canvas, Sparkline, BarChart"},
	{path = "/animations",     index_label = "11", title = "Springs & Motion",        group = "VISUALS & MEDIA", subtitle = "Analytic spring solver & prefers-reduced-motion"},
	{path = "/media",          index_label = "12", title = "Images & SVG Media",      group = "VISUALS & MEDIA", subtitle = "Vector Svg, pre-decoded Image, AsyncImage slots"},

	// SYSTEM & PERF
	{path = "/navigation",     index_label = "13", title = "Navigation & Dialogs",    group = "SYSTEM & PERF",   subtitle = "Stack history, Sheet, FullScreenCover, FIFO dialogs"},
	{path = "/lifecycle",      index_label = "14", title = "Lifecycle & Offline",     group = "SYSTEM & PERF",   subtitle = "4-tier <head> lifecycle templates & recovery"},
	{path = "/resiliency",     index_label = "15", title = "Resiliency & Lab",        group = "SYSTEM & PERF",   subtitle = "Fault isolation, FYRE-* codes & 14 WAI-ARIA attrs"},
	{path = "/benchmark",      index_label = "16", title = "Benchmark Stress",        group = "SYSTEM & PERF",   subtitle = "200-op incremental RenderOp diff stress test"},
}

normalize_route_path :: proc(raw: string) -> string {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 || trimmed == "/" {
		return "/counter"
	}
	if strings.has_prefix(trimmed, BASE_ORIGIN) {
		trimmed = trimmed[len(BASE_ORIGIN):]
		if len(trimmed) == 0 || trimmed == "/" { return "/counter" }
	}
	if trimmed == "/device-native" {
		return "/desktop-native"
	}
	if trimmed[0] != '/' {
		// Accept bare route names like "vss" or "forms"
		for r in SHOWCASE_ROUTES {
			if len(r.path) > 1 && r.path[1:] == trimmed {
				return r.path
			}
		}
		if trimmed == "device-native" { return "/desktop-native" }
		return "/counter"
	}
	if trimmed == "/navigation/detail-1" || trimmed == "/navigation/detail-2" {
		return trimmed
	}
	for r in SHOWCASE_ROUTES {
		if r.path == trimmed {
			return r.path
		}
	}
	return "/counter"
}

route_info_for_path :: proc(path: string) -> Showcase_Route_Info {
	p := normalize_route_path(path)
	if p == "/navigation/detail-1" {
		return Showcase_Route_Info{
			path        = "/navigation/detail-1",
			index_label = "13a",
			title       = "Navigation Detail 1",
			group       = "SYSTEM & PERF",
			subtitle    = "Pushed stack route (depth 1)",
		}
	}
	if p == "/navigation/detail-2" {
		return Showcase_Route_Info{
			path        = "/navigation/detail-2",
			index_label = "13b",
			title       = "Navigation Detail 2",
			group       = "SYSTEM & PERF",
			subtitle    = "Pushed stack route (depth 2)",
		}
	}
	for r in SHOWCASE_ROUTES {
		if r.path == p {
			return r
		}
	}
	return SHOWCASE_ROUTES[0]
}

route_sidebar_path :: proc(path: string) -> string {
	p := normalize_route_path(path)
	if strings.has_prefix(p, "/navigation/") {
		return "/navigation"
	}
	return p
}

route_full_url :: proc(path: string, allocator := context.temp_allocator) -> string {
	p := normalize_route_path(path)
	return strings.concatenate({BASE_ORIGIN, p}, allocator)
}
