package fyre_showcase

// Authentic VSS 1.1.0 shared semantic design tokens (`text/vss`).
// Zero hardcoded dark-only or light-only backgrounds in content views:
// both Light & Dark schemes meet WCAG AA (>= 4.5:1 body text).
TOKENS_VSS :: `/* tokens.vss — Shared Fyre Semantic Tokens (text/vss, VSS 1.1.0) */
:root {
  --fyre-bg: #0f1115;
  --fyre-surface: #17191e;
  --fyre-elevated: #21242b;
  --fyre-border: #2e323a;
  --fyre-fg: #e6edf3;
  --fyre-muted: #9aa4b2;
  --fyre-accent: #ea580c;
  --fyre-accent-text: #fb923c;
  --fyre-info: #3b82f6;
  --fyre-success: #2ea043;
  --fyre-warning: #d29922;
  --fyre-danger: #e5484d;
  --fyre-radius: 10;
  --fyre-gap: 12;
}

@media (prefers-color-scheme: light) {
  :root {
    --fyre-bg: #ffffff;
    --fyre-surface: #f6f8fa;
    --fyre-elevated: #ffffff;
    --fyre-border: #d0d7de;
    --fyre-fg: #1f2328;
    --fyre-muted: #57606a;
    --fyre-accent: #c2410c;
    --fyre-accent-text: #9a3412;
    --fyre-info: #0969da;
    --fyre-success: #1a7f37;
    --fyre-warning: #9a6700;
    --fyre-danger: #cf222e;
    --fyre-radius: 10;
    --fyre-gap: 12;
  }
}
`

// Dialect-specific VSS 1.1.0 stylesheet (`text/skald+vss`).
// Demonstrates @layer, @import, & nesting, var(), @media, truthful @supports,
// one-way attr(name type(<color>), fallback), and reset;.
SKALD_VSS :: `/* skald.vss — Fyre Skald Dialect Stylesheet (text/skald+vss, VSS 1.1.0) */
@layer tokens, base, components, utilities;
@import url("/styles/tokens.vss") layer(tokens);

@layer base {
  .screen-stack {
    padding(20);
    spacing(16);
    background(var(--fyre-bg));
  }
  .hero-title {
    fontSize(22);
    bold();
    foregroundStyle(var(--fyre-fg));
  }
  .section-title {
    fontSize(16);
    bold();
    foregroundStyle(var(--fyre-fg));
  }
  .body-muted {
    fontSize(13);
    foregroundStyle(var(--fyre-muted));
  }
  .accent-value {
    fontSize(32);
    bold();
    foregroundStyle(var(--fyre-accent-text));
  }
}

@layer components {
  .fyre-card {
    padding(16);
    spacing(10);
    background(var(--fyre-surface));
    cornerRadius(var(--fyre-radius));
    border(var(--fyre-border), 1);

    & .card-heading {
      fontSize(15);
      bold();
      foregroundStyle(var(--fyre-fg));
    }
  }

  .vss-attr-swatch {
    padding(12);
    cornerRadius(8);
    background(attr(data-accent type(<color>), #c2410c));
    foregroundStyle(#ffffff);
  }

  .vss-reset-demo {
    padding(16);
    background(#b91c1c);
    cornerRadius(16);
  }

  .vss-reset-demo.cleared {
    reset;
    padding(12);
    background(var(--fyre-elevated));
    border(var(--fyre-border), 1);
    cornerRadius(8);
  }

  .shape-accent {
    fill(var(--fyre-accent));
    stroke(var(--fyre-border), 2);
  }

  .shape-info {
    fill(var(--fyre-info));
    stroke(var(--fyre-border), 2);
  }

  .shape-success {
    fill(var(--fyre-success));
    stroke(var(--fyre-border), 2);
  }
}

@supports (shadow(md)) {
  .supports-probe-yes {
    padding(12);
    cornerRadius(8);
    background(var(--fyre-elevated));
    border(var(--fyre-success), 2);
    shadow(md);
  }
}

@supports (nonExistentFutureModifier(42)) {
  .supports-probe-no {
    background(#ff00ff);
    border(#ff00ff, 4);
  }
}

@layer utilities {
  .mono-caption {
    fontSize(12);
    foregroundStyle(var(--fyre-muted));
  }
  .pill-badge {
    padding(6);
    cornerRadius(999);
    background(var(--fyre-elevated));
    border(var(--fyre-border), 1);
  }
}
`
