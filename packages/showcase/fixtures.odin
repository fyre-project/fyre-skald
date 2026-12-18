package fyre_showcase

import "core:fmt"
import "core:strings"

// Shared `<head>` fragment with VSS link and compact 4-tier lifecycle `<template>` elements (`SPEC.md` §10.2).
COMMON_HEAD_LINKS :: `<link rel="stylesheet" type="text/skald+vss" href="/styles/skald.vss" />
  <template data-fyre-lifecycle="launch"><Col style="padding(28); spacing(10); background(var(--fyre-bg));"><Title>Launching Fyre Skald</Title><Spinner /><Text class="body-muted">Preparing native Vulkan renderer...</Text></Col></template>
  <template data-fyre-lifecycle="connecting"><Col style="padding(24); spacing(10); background(var(--fyre-surface)); cornerRadius(10); border(var(--fyre-border), 1);"><Title>Connecting to Crane</Title><Spinner /><Row style="spacing(8);"><Button action="retry" variant="primary" title="Retry" /><Button action="back" variant="plain" title="Back" /></Row></Col></template>
  <template data-fyre-lifecycle="disconnected"><Col style="padding(24); spacing(10); background(var(--fyre-surface)); cornerRadius(10); border(var(--fyre-warning), 1);"><Title>Connection Interrupted</Title><Text context="errorMessage">Offline or upstream stream closed.</Text><Row style="spacing(8);"><Button action="retry" variant="primary" title="Reconnect" /><Button action="reload" variant="plain" title="Reload" /></Row></Col></template>
  <template data-fyre-lifecycle="error"><Col style="padding(24); spacing(10); background(var(--fyre-surface)); cornerRadius(10); border(var(--fyre-danger), 1);"><Title>Navigation Error</Title><Text context="statusCode">HTTP 503</Text><Text context="errorMessage">Unable to load VML document.</Text><Text context="failedURL" class="mono-caption">https://skald.fyre.local</Text><Row style="spacing(8);"><Button action="retry" variant="primary" title="Try Again" /><Button action="back" variant="plain" title="Back" /></Row></Col></template>`

VML_COUNTER :: `<!doctype skald+vml>
<vml>
<head>
  <title>Counter &amp; Overview</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Fyre Skald — Counter &amp; Overview" subtitle="Native Odin + Vulkan 1.3 + SDL3 client driven end-to-end by crane-mock v0.3.0">
      <WrapRow style="spacing(8);">
        <Badge tone="primary">dialect: skald</Badge>
        <Badge tone="success">crane-mock v0.3.0</Badge>
        <Badge tone="info">client-spec v1.2.0</Badge>
        <Badge tone="warning">VML 2.1.0 + VSS 1.1.0</Badge>
      </WrapRow>
      <Text class="body-muted">Every click below sends a unidirectional Input_Activate event into Crane and receives an incremental Set_Text RenderOp commit without tearing down the document.</Text>
    </Card>

    <Card title="Incremental Counter (Zero Full Teardown)">
      <Row style="spacing(16);">
        <Col style="spacing(4);">
          <Text class="body-muted">Server-Owned Value</Text>
          <Text id="counter-value" class="accent-value">0</Text>
        </Col>
        <Col style="spacing(4);">
          <Text class="body-muted">Commit Telemetry</Text>
          <Text id="counter-commits" class="mono-caption">Incremental diffs: 0 · Last action: initial mount</Text>
        </Col>
      </Row>
      <Row style="spacing(10);">
        <Button id="btn-inc" variant="primary" title="+1 Increment" />
        <Button id="btn-dec" title="-1 Decrement" />
        <Button id="btn-add5" title="+5 Burst" />
        <Button id="btn-reset" variant="danger" title="Reset" />
      </Row>
    </Card>

    <Card title="4-Layer Architecture Guarantee">
      <Grid columns="3" style="spacing(10);">
        <Col class="fyre-card">
          <Text class="card-heading">Layer 1: Bridge</Text>
          <Text class="body-muted">Direct Odin C FFI to Zig libcrane_mock.a, binary wire codec, atomic NodeStore, URL/font guards.</Text>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">Layer 2: Runtime</Text>
          <Text class="body-muted">Boot-frozen DialectManifest, 80+ Skald widgets, VSS modifier engine, 4 privacy-safe capabilities.</Text>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">Layer 3: Opt-In</Text>
          <Text class="body-muted">Location, Motion, and Notifications live in isolated opt-in packages — zero leakage into default builds.</Text>
        </Col>
      </Grid>
    </Card>
  </Col>
</body>
</vml>
`

// Dynamic route builder for `/desktop-native` showing the REAL RFC 9110 `Accept` header!
build_desktop_native_vml :: proc(
	accept_header: string,
	preset_name: string,
	viewport_w, viewport_h, scale: f64,
	color_scheme: string,
	reduced_motion: bool,
	cap_count: int,
	allocator := context.allocator,
) -> string {
	esc_accept, _ := strings.replace_all(accept_header, "&", "&amp;", context.temp_allocator)
	esc_accept, _ = strings.replace_all(esc_accept, "<", "&lt;", context.temp_allocator)
	esc_accept, _ = strings.replace_all(esc_accept, ">", "&gt;", context.temp_allocator)
	motion_str := "reduce" if reduced_motion else "no-preference"
	return fmt.aprintf(`<!doctype skald+vml>
<vml>
<head>
  <title>Desktop Native (Accept)</title>
  %s
</head>
<body>
  <Col class="screen-stack">
    <Card title="Desktop Native Negotiation (RFC 9110 Accept)" subtitle="Dynamic route rendered by Crane using the real live Accept header from Fyre Skald">
      <Text class="body-muted">Switch desktop presets below to push a new ClientProfile into Crane and inspect the live negotiated Accept header:</Text>
      <Row style="spacing(8);">
        <Button id="preset-macos" variant="primary" title="macOS (MoltenVK)" />
        <Button id="preset-linux" title="Linux (Wayland/X11)" />
        <Button id="preset-windows" title="Windows (Vulkan)" />
        <Button id="preset-omarchy" title="Omarchy (Hyprland)" />
      </Row>
    </Card>

    <Card title="Live HTTP Accept Header Received by Server">
      <CodeBlock id="accept-header-code">%s</CodeBlock>
      <WrapRow style="spacing(8);">
        <Badge tone="primary">preset: %s</Badge>
        <Badge tone="info">viewport: %.0fx%.0f @ %.1fx</Badge>
        <Badge tone="success">color-scheme: %s</Badge>
        <Badge tone="warning">reduced-motion: %s</Badge>
        <Badge tone="neutral">capabilities: %d</Badge>
      </WrapRow>
    </Card>

    <Card title="Dialect Contract Verification">
      <Text class="body-muted">• VML Media Type: text/skald+vml  • VSS Media Type: text/skald+vss  • Shared Tokens: text/vss</Text>
      <Text class="body-muted">• Boot-frozen DialectManifest verified via CRANE_QUERY_DIALECT_MANIFEST (tag 14).</Text>
      <Text class="body-muted">• Concrete color-scheme token always emitted (never bare "system").</Text>
    </Card>
  </Col>
</body>
</vml>
`, COMMON_HEAD_LINKS, esc_accept, preset_name, viewport_w, viewport_h, scale, color_scheme, motion_str, cap_count, allocator = allocator)
}

VML_VSS :: `<!doctype skald+vml>
<vml>
<head>
  <title>View Style Sheets (VSS)</title>
  ` + COMMON_HEAD_LINKS + `
  <style type="text/skald+vss">
    .inline-override-box {
      padding(14);
      cornerRadius(10);
      background(var(--fyre-elevated));
      border(var(--fyre-accent), 2);
    }
  </style>
</head>
<body>
  <Col class="screen-stack">
    <Card title="View Style Sheets — VSS 1.1.0" subtitle="Dual-stylesheet cascade: skald.vss + @import tokens.vss + inline &lt;style&gt; + @supports + attr() + reset;">
      <Text class="body-muted">Open the 3-tab Source Inspector (&lt;/&gt; Source) to inspect VML, skald.vss, and tokens.vss side-by-side and toggle Light/Dark themes live.</Text>
    </Card>

    <Grid columns="2" style="spacing(12);">
      <Col class="supports-probe-yes">
        <Text class="section-title">@supports (shadow(md)) — TRUE</Text>
        <Text class="body-muted">Lock-free signature probe verified shadow(md) is genuinely implemented; green border + elevation active.</Text>
      </Col>
      <Col class="fyre-card supports-probe-no">
        <Text class="section-title">@supports (nonExistentFutureModifier(42)) — FALSE</Text>
        <Text class="body-muted">Unsupported modifier probe returned false cleanly — magenta fallback rule NOT applied.</Text>
      </Col>
    </Grid>

    <Card title="One-Way attr(data-accent type(&lt;color&gt;), fallback)">
      <Row style="spacing(10);">
        <Col class="vss-attr-swatch" data-accent="#0284c7">
          <Text style="bold(); foregroundStyle(#ffffff);">Ocean #0284c7</Text>
          <Text style="fontSize(12); foregroundStyle(#e0f2fe);">Read from data-accent</Text>
        </Col>
        <Col class="vss-attr-swatch" data-accent="#15803d">
          <Text style="bold(); foregroundStyle(#ffffff);">Emerald #15803d</Text>
          <Text style="fontSize(12); foregroundStyle(#dcfce7);">Read from data-accent</Text>
        </Col>
        <Col class="vss-attr-swatch">
          <Text style="bold(); foregroundStyle(#ffffff);">Fallback #c2410c</Text>
          <Text style="fontSize(12); foregroundStyle(#ffedd5);">No data-accent attr</Text>
        </Col>
      </Row>
    </Card>

    <Grid columns="2" style="spacing(12);">
      <Col class="inline-override-box">
        <Text class="section-title">Inline &lt;style&gt; Cascade</Text>
        <Text class="body-muted">Accent border resolved via inline document &lt;style&gt; block using var(--fyre-accent) from tokens.vss.</Text>
      </Col>
      <Col class="vss-reset-demo cleared">
        <Text class="section-title">reset; Declaration</Text>
        <Text class="body-muted">Red background cleared by reset; and replaced with theme-aware elevated surface.</Text>
      </Col>
    </Grid>
  </Col>
</body>
</vml>
`

VML_TYPOGRAPHY :: `<!doctype skald+vml>
<vml>
<head>
  <title>Typography &amp; Fonts</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Typography Scale &amp; Binary SFNT Fonts" subtitle="Skald embedded Inter Variable + system SFNSMono monospace + binary FontFace pipeline">
      <Title style="fontSize(26); bold();">Display Headline — Inter Variable 26px</Title>
      <Title style="fontSize(20); bold();">Section Title — Inter Variable 20px</Title>
      <Text style="fontSize(15); bold();">Bold Body Emphasis — 15px crisp atlas glyphs</Text>
      <Text style="fontSize(14); italic();">Italic Caption Style — clean editorial rhythm</Text>
      <SelectableText>SelectableText: Click and drag across this line to test Skald native text selection and Cmd/Ctrl+C copy.</SelectableText>
      <Row style="spacing(8);">
        <Text class="body-muted">Shortcuts:</Text>
        <Kbd>Cmd+I</Kbd>
        <Kbd>Cmd+R</Kbd>
        <Kbd>Cmd+T</Kbd>
      </Row>
    </Card>

    <Card title="True Monospace CodeBlock">
      <CodeBlock>package fyre_skald

engine_start(&amp;engine) // freezes DialectManifest into crane-mock v0.3.0
engine_navigate(&amp;engine, "https://skald.fyre.local/typography")</CodeBlock>
    </Card>

    <Card title="Binary FontFace Payload Validation">
      <Text id="font-status" class="body-muted">Binary SFNT (.ttf/.otf/.ttc) accepted via FontFace; raw .woff/.woff2 rejected with FYRE-FONT-002.</Text>
      <Row style="spacing(10);">
        <Button id="btn-font-sfnt" variant="primary" title="Register Valid SFNT Face" />
        <Button id="btn-font-woff2" variant="danger" title="Test WOFF2 Rejection (FYRE-FONT-002)" />
      </Row>
    </Card>
  </Col>
</body>
</vml>
`

VML_BUTTONS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Buttons &amp; Actions</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Semantic Buttons &amp; Action Variants" subtitle="Every click emits Input_Activate to Crane with zero local state mutation">
      <WrapRow style="spacing(10);">
        <Button id="act-primary" variant="primary" title="Primary Action" />
        <Button id="act-secondary" title="Secondary Action" />
        <Button id="act-success" variant="success" title="Confirm Success" />
        <Button id="act-danger" variant="danger" title="Destructive Action" />
        <Button id="act-plain" variant="plain" title="Plain Ghost" />
        <Button id="act-disabled" disabled="true" title="Disabled (Inert)" />
      </WrapRow>
      <Text id="buttons-status" class="mono-caption">Last action: none yet — click any enabled button above.</Text>
    </Card>

    <Card title="Sanitized Navigation &amp; ShareLink">
      <Text class="body-muted">Navigation links pass through bridge.sanitize_url(.Navigation) before dispatch.</Text>
      <WrapRow style="spacing(12);">
        <Link title="Safe Link → /counter" destination="/counter" />
        <Link title="Safe Link → /vss" destination="/vss" />
        <Link title="Blocked Unsafe Link (javascript:)" destination="javascript:alert(1)" />
        <ShareLink title="Share Fyre Skald" item="https://github.com/fyre-project/fyre-skald" />
      </WrapRow>
    </Card>
  </Col>
</body>
</vml>
`

VML_FORMS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Forms &amp; Controls</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Strictly Unidirectional Forms &amp; Controls" subtitle="Controls emit EditControl with edit_revision; server echoes incremental SetControlState (ZERO ResetDocument)">
      <Text id="forms-summary" class="mono-caption">Name: "Ada Lovelace" · Tier: Pro · Region: US-East · Alerts: ON · Volume: 72% · Revisions: 0</Text>
    </Card>

    <Grid columns="2" style="spacing(12);">
      <Card title="Text, Search &amp; Numeric Inputs">
        <FormRow label="Full Name">
          <TextField id="form-name" value="Ada Lovelace" placeholder="Enter your name" />
        </FormRow>
        <FormRow label="API Token">
          <SecureField id="form-secret" value="fyre_sk_live_99" placeholder="Secret token" />
        </FormRow>
        <FormRow label="Quick Filter">
          <SearchField id="form-search" value="" placeholder="Search modules..." />
        </FormRow>
        <FormRow label="Seats (NumberInput)">
          <NumberInput id="form-qty" value="4" min="1" max="100" step="1" />
        </FormRow>
      </Card>

      <Card title="Toggles, Checkboxes &amp; Choices">
        <Checkbox id="form-terms" checked="true" label="Accept strict unidirectional contract" />
        <Toggle id="form-alerts" isOn="true" label="Real-time RenderOp telemetry" />
        <FormRow label="Plan Tier">
          <RadioGroup id="form-tier" options="Starter,Pro,Enterprise" value="Pro" direction="row" />
        </FormRow>
        <FormRow label="Deployment Region">
          <Select id="form-region" options="US-East,EU-Central,AP-Tokyo" value="US-East" placeholder="Select region" />
        </FormRow>
        <FormRow label="UI Density">
          <SegmentedControl id="form-density" options="Compact,Cozy,Spacious" value="Cozy" />
        </FormRow>
      </Card>
    </Grid>

    <Grid columns="2" style="spacing(12);">
      <Card title="Range, Stepper &amp; Rating">
        <FormRow label="Render Scale Volume">
          <Slider id="form-volume" value="72" min="0" max="100" />
        </FormRow>
        <FormRow label="Pipeline Stage (Stepper)">
          <Stepper id="form-steps" steps="Parse,Diff,Layout,Present" value="2" />
        </FormRow>
        <FormRow label="Frame Smoothness Rating">
          <Rating id="form-rating" value="5" max="5" />
        </FormRow>
      </Card>

      <Card title="Date, Time &amp; Color Pickers">
        <FormRow label="Release Date">
          <DatePicker id="form-date" value="2026-12-18" placeholder="YYYY-MM-DD" />
        </FormRow>
        <FormRow label="Deploy Window">
          <TimePicker id="form-time" value="14:30" placeholder="HH:MM" />
        </FormRow>
        <FormRow label="Accent Color">
          <ColorPicker id="form-color" value="#ea580c" />
        </FormRow>
      </Card>
    </Grid>
  </Col>
</body>
</vml>
`

VML_INDICATORS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Indicators &amp; Feedback</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Progress, Spinner &amp; Gauge" subtitle="Incremental attribute updates without rebuilding surrounding containers">
      <ProgressView id="ind-progress" value="0.65" />
      <Row style="spacing(10);">
        <Button id="btn-prog-plus" variant="primary" title="+15% Progress" />
        <Button id="btn-prog-reset" title="Reset to 10%" />
        <Spinner />
        <Text id="ind-progress-label" class="mono-caption">65% complete</Text>
      </Row>
      <Row style="spacing(16);">
        <Gauge id="ind-gauge-gpu" value="0.82" label="Vulkan Throughput" />
        <Gauge id="ind-gauge-mem" value="0.34" label="Atlas Utilization" />
      </Row>
    </Card>

    <Card title="Badges, Chips &amp; Avatars">
      <WrapRow style="spacing(8);">
        <Badge tone="primary">Primary</Badge>
        <Badge tone="success">Passing</Badge>
        <Badge tone="warning">Pending</Badge>
        <Badge tone="danger">Blocked</Badge>
        <Badge tone="neutral">Neutral</Badge>
        <Chip id="chip-vulkan" label="Vulkan 1.3" tone="primary" />
        <Chip id="chip-sdl3" label="SDL3" tone="success" />
        <Avatar initials="BC" />
        <Avatar initials="FS" />
      </WrapRow>
    </Card>

    <Card title="Semantic Alerts &amp; ARIA Live Region">
      <Alert tone="info" title="Connected to crane-mock v0.3.0" description="All render batches validated with atomic sequence checks." />
      <Alert tone="success" title="Zero Memory Leaks" description="Odin tracking allocator confirmed 0 leaked bytes across runtime suites." />
      <Alert tone="warning" title="Pinned Upstream Skald Commit" description="Run scripts/update-skald-pin.sh weekly to roll Skald safely." />
      <Text id="aria-live-status" aria-live="polite" class="mono-caption">Live region ready — press +15% Progress to publish an accessible status update.</Text>
    </Card>
  </Col>
</body>
</vml>
`

VML_LAYOUT :: `<!doctype skald+vml>
<vml>
<head>
  <title>Layout &amp; Grids</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Grid, WrapRow, Flex &amp; Cards" subtitle="Native Skald flexbox and grid layout primitives driven by VSS tokens">
      <Grid columns="3" style="spacing(10);">
        <Col class="fyre-card">
          <Text class="card-heading">Col / VStack</Text>
          <Text class="body-muted">Vertical flow with consistent gap and cross-axis alignment.</Text>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">Row / HStack</Text>
          <Text class="body-muted">Horizontal layout with Spacer() and flexible grow weights.</Text>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">WrapRow</Text>
          <Text class="body-muted">Automatic multi-line wrapping for chips, tags, and action clusters.</Text>
        </Col>
      </Grid>
      <Divider />
      <WrapRow style="spacing(8);">
        <Badge tone="primary">Tag 01</Badge>
        <Badge tone="info">Tag 02</Badge>
        <Badge tone="success">Tag 03</Badge>
        <Badge tone="warning">Tag 04</Badge>
        <Badge tone="danger">Tag 05</Badge>
        <Badge tone="neutral">Tag 06</Badge>
      </WrapRow>
    </Card>

    <Card title="Interactive SplitView (Draggable Pane Divider)">
      <SplitView ratio="0.42" style="height(140);">
        <Col class="fyre-card">
          <Text class="card-heading">Leading Pane</Text>
          <Text class="body-muted">Drag the divider handle to resize panes smoothly.</Text>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">Trailing Detail Pane</Text>
          <Text class="body-muted">Both sides reflow natively inside Skald's Vulkan pass.</Text>
        </Col>
      </SplitView>
    </Card>
  </Col>
</body>
</vml>
`

VML_COLLECTIONS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Lists &amp; Tables</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="10,000-Row Virtualized List (O(visible) Rendering)" subtitle="Only visible rows + overscan window are built per frame — scroll freely at 120+ FPS">
      <VirtualList id="virtual-10k" virtualCount="10000" rowHeight="34" style="height(210);" />
    </Card>

    <Card title="Incremental TabView (Zero Document Reset)">
      <TabView id="collections-tabs" selectedIndex="0">
        <Tab title="Data Table">
          <Table id="collections-table" columns="Client,Language,Backend,Status" rows="fyre-skald|Odin|Vulkan 1.3 + SDL3|Conformance Ready;fyre-swiftui|Swift|SwiftUI|Verified;fyre-jetpack|Kotlin|Jetpack Compose|Verified;fyre-qt|C++20|Qt 6 QML|Verified;fyre-rune|Rust|Rune GPU|Verified" />
        </Tab>
        <Tab title="Hierarchy Tree">
          <Tree id="collections-tree" rows="0:fyre-skald;1:packages/bridge (Layer 1);1:packages/skald (Layer 2);1:packages/location (Layer 3);1:packages/motion (Layer 3);1:packages/notifications (Layer 3);1:packages/showcase (Layer 4)" selected="0" />
        </Tab>
        <Tab title="Accordion &amp; Disclosure">
          <Accordion>
            <Collapsible title="How does VirtualList handle 10,000 rows?" isExpanded="true">
              <Text class="body-muted">Skald computes the exact visible index window from scroll_y and row_height, emitting only ~10 row views per frame.</Text>
            </Collapsible>
            <Collapsible title="Does switching tabs rebuild the VML document?">
              <Text class="body-muted">No — TabView emits a custom select event and Crane updates selectedIndex via an incremental Set_Attr op.</Text>
            </Collapsible>
          </Accordion>
        </Tab>
      </TabView>
    </Card>
  </Col>
</body>
</vml>
`

VML_GRAPHICS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Graphics &amp; Canvas</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="VSS §11 Shapes (Fill &amp; Stroke)" subtitle="Shape-context modifiers resolved natively through Skald's antialiased Vulkan batcher">
      <Row style="spacing(18);">
        <Col style="spacing(6);">
          <Rectangle class="shape-accent" width="110" height="68" />
          <Text class="mono-caption">Rectangle</Text>
        </Col>
        <Col style="spacing(6);">
          <RoundedRectangle class="shape-info" width="110" height="68" cornerRadius="14" />
          <Text class="mono-caption">RoundedRectangle</Text>
        </Col>
        <Col style="spacing(6);">
          <Circle class="shape-success" width="68" height="68" />
          <Text class="mono-caption">Circle</Text>
        </Col>
        <Col style="spacing(6);">
          <Capsule class="shape-accent" width="128" height="52" />
          <Text class="mono-caption">Capsule</Text>
        </Col>
      </Row>
    </Card>

    <Grid columns="2" style="spacing(12);">
      <Card title="Vector Canvas (Native GPU Painter)">
        <Canvas id="graphics-canvas" width="380" height="150" />
      </Card>
      <Card title="Sparkline &amp; BarChart Telemetry">
        <Sparkline id="graphics-spark" values="18,24,21,36,42,39,55,61,58,74,82,79" unit="FPS" />
        <BarChart id="graphics-bars" values="42,68,54,88,76,94" />
      </Card>
    </Grid>
  </Col>
</body>
</vml>
`

VML_ANIMATIONS :: `<!doctype skald+vml>
<vml>
<head>
  <title>Springs &amp; Motion</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Analytic Springs &amp; Reduced-Motion Accessibility" subtitle="Damped harmonic spring solver with automatic 0ms instant snap under prefers-reduced-motion">
      <Text id="anim-status" class="body-muted">Spring Motion ACTIVE (stiffness=280, damping=24) · Card: Compact (240x64)</Text>
      <Row style="spacing(10);">
        <Button id="btn-anim-size" variant="primary" title="Toggle Animated Card Size" />
        <Button id="btn-anim-reduce" title="Toggle prefers-reduced-motion" />
      </Row>
      <Col id="anim-card" width="240" height="64" style="padding(14); cornerRadius(10); background(var(--fyre-info));">
        <Text id="anim-card-label" style="bold(); foregroundStyle(#ffffff);">Compact Surface (240x64)</Text>
        <Text style="fontSize(12); foregroundStyle(#dbeafe);">Spring-interpolated geometry from server attributes</Text>
      </Col>
    </Card>
  </Col>
</body>
</vml>
`

VML_MEDIA :: `<!doctype skald+vml>
<vml>
<head>
  <title>Images &amp; SVG Media</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Crisp Vector Svg &amp; Pre-Decoded Raster Image" subtitle="Faceted Glass Planes rendered with antialiased Vulkan polygons + 4096x4096-capped Image decoding">
      <Row style="spacing(20);">
        <Col class="fyre-card" style="spacing(8);">
          <Text class="card-heading">Native Vector &lt;Svg&gt;</Text>
          <Svg width="96" height="96" />
          <Text class="mono-caption">96x96 Faceted Glass Planes</Text>
        </Col>
        <Col class="fyre-card" style="spacing(8);">
          <Text class="card-heading">Raster &lt;Image&gt;</Text>
          <Image src="assets/fyre-preview.png" width="220" height="124" alt="Fyre Brand Preview" />
          <Text class="mono-caption">assets/fyre-preview.png</Text>
        </Col>
      </Row>
    </Card>

    <Card title="AsyncImage Phase Slots (phase.empty &amp; phase.failure)">
      <Grid columns="2" style="spacing(12);">
        <Col class="fyre-card">
          <Text class="card-heading">Empty Source Slot</Text>
          <AsyncImage src="" width="240" height="72">
            <Template name="phase.empty">
              <Alert tone="info" title="phase.empty Slot Active" description="Rendered cleanly when AsyncImage has no URL yet." />
            </Template>
          </AsyncImage>
        </Col>
        <Col class="fyre-card">
          <Text class="card-heading">Failure Fallback Slot</Text>
          <AsyncImage src="assets/does-not-exist-preview.png" width="240" height="72">
            <Template name="phase.failure">
              <Alert tone="warning" title="phase.failure Slot Active" description="Graceful template fallback when image load fails." />
            </Template>
          </AsyncImage>
        </Col>
      </Grid>
    </Card>
  </Col>
</body>
</vml>
`

VML_NAVIGATION :: `<!doctype skald+vml>
<vml>
<head>
  <title>Navigation &amp; Dialogs</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Navigation Stack &amp; History" subtitle="Push/pop stack routes coordinated through Crane without destroying state">
      <WrapRow style="spacing(10);">
        <Button id="nav-push-1" variant="primary" title="Push /navigation/detail-1" />
        <Button id="nav-push-2" title="Push /navigation/detail-2" />
        <Button id="nav-back" title="Go Back" />
        <Button id="nav-root" variant="plain" title="Pop to Root" />
      </WrapRow>
    </Card>

    <Card title="Strictly Unidirectional Sheet vs FullScreenCover" subtitle="Server owns presented attribute; dismiss emits upward event so modals always reopen cleanly">
      <Text id="nav-modal-status" class="mono-caption">Sheet: closed · FullScreenCover: closed</Text>
      <Row style="spacing(10);">
        <Button id="btn-open-sheet" variant="primary" title="Present Sheet" />
        <Button id="btn-open-cover" title="Present FullScreenCover" />
      </Row>
      <Sheet id="nav-sheet" title="Unidirectional Sheet Modal" presented="false">
        <Col style="spacing(10);">
          <Text>This Sheet is owned by Crane (presented="true"). Pressing Escape or Close emits an upward dismiss event.</Text>
          <Button id="btn-close-sheet" variant="primary" title="Close Sheet" />
        </Col>
      </Sheet>
      <FullScreenCover id="nav-cover" title="Full-Screen Cover Presentation" presented="false">
        <Col style="spacing(12);">
          <Text>Distinct FullScreenCover presentation surface. Closing returns control cleanly so it can be reopened repeatedly.</Text>
          <Button id="btn-close-cover" variant="danger" title="Dismiss Cover" />
        </Col>
      </FullScreenCover>
    </Card>

    <Card title="FIFO Native Dialog Queue (Alert / Confirm / Prompt)">
      <Text id="nav-dialog-status" class="mono-caption">Last dialog response: none</Text>
      <Row style="spacing(10);">
        <Button id="btn-dlg-alert" title="Queue Alert" />
        <Button id="btn-dlg-confirm" title="Queue Confirm" />
        <Button id="btn-dlg-prompt" title="Queue Prompt" />
      </Row>
    </Card>
  </Col>
</body>
</vml>
`

VML_NAV_DETAIL_1 :: `<!doctype skald+vml>
<vml>
<head>
  <title>Navigation Detail 1</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Navigation Stack — Detail 1" subtitle="Route: /navigation/detail-1">
      <Breadcrumb segments="Navigation,Detail 1" />
      <Text class="body-muted">You pushed Detail 1 onto the Crane navigation stack. Push deeper or pop back cleanly.</Text>
      <Row style="spacing(10);">
        <Button id="nav-push-2" variant="primary" title="Push /navigation/detail-2" />
        <Button id="nav-back" title="Go Back" />
        <Button id="nav-root" variant="plain" title="Pop to /navigation" />
      </Row>
    </Card>
  </Col>
</body>
</vml>
`

VML_NAV_DETAIL_2 :: `<!doctype skald+vml>
<vml>
<head>
  <title>Navigation Detail 2</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Navigation Stack — Detail 2" subtitle="Route: /navigation/detail-2 (depth 2)">
      <Breadcrumb segments="Navigation,Detail 1,Detail 2" />
      <Text class="body-muted">Deep stack leaf screen. Pop to Detail 1 or jump directly back to /navigation root.</Text>
      <Row style="spacing(10);">
        <Button id="nav-back" variant="primary" title="Back to Detail 1" />
        <Button id="nav-root" variant="plain" title="Pop to /navigation" />
      </Row>
    </Card>
  </Col>
</body>
</vml>
`

VML_LIFECYCLE :: `<!doctype skald+vml>
<vml>
<head>
  <title>Lifecycle &amp; Offline</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="4-Tier Lifecycle Templates &amp; Offline Recovery" subtitle="All overlays render real &lt;template data-fyre-lifecycle=&quot;...&quot;&gt; VML through the Skald renderer">
      <Text id="lifecycle-status" class="mono-caption">Connectivity: Online · Active Overlay: none · Cached origins: 1</Text>
      <WrapRow style="spacing(10);">
        <Button id="lc-show-connecting" variant="primary" title="Preview Connecting" />
        <Button id="lc-show-disconnected" title="Preview Disconnected" />
        <Button id="lc-show-error" variant="danger" title="Preview Error" />
        <Button id="lc-toggle-offline" title="Toggle Offline Mode" />
        <Button id="lc-clear" variant="plain" title="Clear Overlay" />
      </WrapRow>
      <Text class="body-muted">When an overlay is displayed, click its Retry, Reload, or Go Back button to verify real lifecycle recovery.</Text>
    </Card>
  </Col>
</body>
</vml>
`

VML_RESILIENCY :: `<!doctype skald+vml>
<vml>
<head>
  <title>Resiliency &amp; Lab</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="Fault Isolation, Diagnostics &amp; 14 WAI-ARIA Attributes" subtitle="Intentional malformed VML, unknown tags, unsafe URLs, and faulty custom views never crash the UI">
      <Text id="resiliency-summary" class="mono-caption">Graceful degradation active — surrounding siblings continue rendering normally.</Text>
    </Card>

    <Card title="Intentional Diagnostic Triggers (FYRE-TAG / FYRE-MOD / FYRE-ATTR / FYRE-VIEW)">
      <UnknownWidget label="Unknown element triggers FYRE-TAG-001" />
      <vstack><Text>Lowercase typo triggers FYRE-TAG-002 suggestion</Text></vstack>
      <AsyncImage src="assets/missing-slot.png" requireSlot="phase.loading" width="220" height="44" />
      <Text style="bold(); unknownModifier(123); padding(NaN);" width="NaN">Malformed modifier + NaN attribute sanitized safely</Text>
      <Link title="Blocked Unsafe URL (FYRE-ATTR-001)" destination="javascript:void(0)" />
      <FaultyDemoView />
    </Card>

    <Card title="Full 14 WAI-ARIA Attributes Coverage">
      <Button
        id="aria-test-btn"
        variant="primary"
        title="Accessible Verified Action"
        role="button"
        aria-label="Submit verification check"
        aria-description="Verifies all 14 SPEC.md §10.4 WAI-ARIA attributes"
        aria-hidden="false"
        aria-level="2"
        aria-checked="true"
        aria-selected="true"
        aria-expanded="false"
        aria-disabled="false"
        aria-valuenow="75"
        aria-valuemin="0"
        aria-valuemax="100"
        aria-valuetext="75 percent complete"
        aria-live="polite"
      />
      <Text id="aria-heading" class="section-title">All 14 SPEC.md §10.4 ARIA Attributes Attached</Text>
      <Text id="aria-desc" class="body-muted">role, aria-label, aria-description, aria-hidden, aria-level, aria-checked, aria-selected, aria-expanded, aria-disabled, aria-valuenow, aria-valuemin, aria-valuemax, aria-valuetext, aria-live.</Text>
    </Card>
  </Col>
</body>
</vml>
`

VML_BENCHMARK :: `<!doctype skald+vml>
<vml>
<head>
  <title>Benchmark Stress</title>
  ` + COMMON_HEAD_LINKS + `
</head>
<body>
  <Col class="screen-stack">
    <Card title="200-Op Incremental RenderOp Diff Stress Burst" subtitle="Applies 200 live RenderOps atomically through crane-mock v0.3.0 with zero document resets">
      <Row style="spacing(12);">
        <Button id="btn-bench-burst" variant="primary" title="Run 200-Op Diff Burst" />
        <Text id="bench-result" class="mono-caption">Ready — click to run 200 incremental RenderOps</Text>
      </Row>
    </Card>

    <Card title="Live Mutated Metric Nodes (20 Hot Rows)">
      <Grid columns="2" style="spacing(6);">
        <Text id="bench-row-0" class="mono-caption">Metric 00: idle (0 ops)</Text>
        <Text id="bench-row-1" class="mono-caption">Metric 01: idle (0 ops)</Text>
        <Text id="bench-row-2" class="mono-caption">Metric 02: idle (0 ops)</Text>
        <Text id="bench-row-3" class="mono-caption">Metric 03: idle (0 ops)</Text>
        <Text id="bench-row-4" class="mono-caption">Metric 04: idle (0 ops)</Text>
        <Text id="bench-row-5" class="mono-caption">Metric 05: idle (0 ops)</Text>
        <Text id="bench-row-6" class="mono-caption">Metric 06: idle (0 ops)</Text>
        <Text id="bench-row-7" class="mono-caption">Metric 07: idle (0 ops)</Text>
        <Text id="bench-row-8" class="mono-caption">Metric 08: idle (0 ops)</Text>
        <Text id="bench-row-9" class="mono-caption">Metric 09: idle (0 ops)</Text>
        <Text id="bench-row-10" class="mono-caption">Metric 10: idle (0 ops)</Text>
        <Text id="bench-row-11" class="mono-caption">Metric 11: idle (0 ops)</Text>
        <Text id="bench-row-12" class="mono-caption">Metric 12: idle (0 ops)</Text>
        <Text id="bench-row-13" class="mono-caption">Metric 13: idle (0 ops)</Text>
        <Text id="bench-row-14" class="mono-caption">Metric 14: idle (0 ops)</Text>
        <Text id="bench-row-15" class="mono-caption">Metric 15: idle (0 ops)</Text>
        <Text id="bench-row-16" class="mono-caption">Metric 16: idle (0 ops)</Text>
        <Text id="bench-row-17" class="mono-caption">Metric 17: idle (0 ops)</Text>
        <Text id="bench-row-18" class="mono-caption">Metric 18: idle (0 ops)</Text>
        <Text id="bench-row-19" class="mono-caption">Metric 19: idle (0 ops)</Text>
      </Grid>
    </Card>
  </Col>
</body>
</vml>
`

static_vml_for_route :: proc(path: string) -> string {
	switch normalize_route_path(path) {
	case "/counter":             return VML_COUNTER
	case "/vss":                 return VML_VSS
	case "/typography":          return VML_TYPOGRAPHY
	case "/buttons":             return VML_BUTTONS
	case "/forms":               return VML_FORMS
	case "/indicators":          return VML_INDICATORS
	case "/layout":              return VML_LAYOUT
	case "/collections":         return VML_COLLECTIONS
	case "/graphics":            return VML_GRAPHICS
	case "/animations":          return VML_ANIMATIONS
	case "/media":               return VML_MEDIA
	case "/navigation":          return VML_NAVIGATION
	case "/navigation/detail-1": return VML_NAV_DETAIL_1
	case "/navigation/detail-2": return VML_NAV_DETAIL_2
	case "/lifecycle":           return VML_LIFECYCLE
	case "/resiliency":          return VML_RESILIENCY
	case "/benchmark":           return VML_BENCHMARK
	}
	return VML_COUNTER
}
