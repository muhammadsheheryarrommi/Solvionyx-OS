# Aurora Design Language

Derived 2026-09-07 from `design/reference/` (concept video frames + the four standalone
mockups: Dashboard widgets, Desktop with dock, Drives/Settings, Paper). This is
Milestone 1 STEP 1's required deliverable — **implementation (STEP 2) does not start
until this file is signed off.**

Colors below are not eyeballed. They're sampled directly from pixel data in the
reference stills (`video-11.jpg`, `video-15.jpg`, `video-01.jpg`, the Drives webp) with
a small Python/Pillow script, then lightly adjusted only where the raw sample was
clearly softened by JPEG compression or motion blur. Where I adjusted a value I say so.

---

## 1. Accent ramp and surface colors

| Token | Hex | Sampled from | Use |
|---|---|---|---|
| `surface` | `#E3EDF3` | Averaged across 6 card backgrounds (Volume, Apps, Drives, Settings panels) | Default card/panel fill — a light, faintly blue-tinted "frosted glass," not pure white |
| `surface-raised` | `#F5FAFC` | Lightened from `surface` | Popover/menu backgrounds, sits above `surface` |
| `wallpaper-deep` | `#1D6CA7` | Volume bar fill, `video-11.jpg` (1920x1080) @ (249,405) | Wallpaper gradient dark stop; also doubles as the "strong" interactive state (filled progress, pressed buttons) |
| `wallpaper-mid` | `#3E90BD` | Drives wallpaper corner sample | Wallpaper gradient mid stop |
| `wallpaper-teal` | `#4FCFD2` | Cyan bubble highlight, `video-11.jpg` @ (1824,216) | Wallpaper gradient light stop; secondary accent for hover/highlight chips |
| `accent` | `#2F8FE0` | Interpolated between the sampled active-tab blue (`#75CEEC`) and the sampled fill blue (`#1D6CA7`) — the actual UI chrome sits between these two in every still, never as saturated as the fill and never as pale as the tab highlight | Primary interactive color: buttons, active tab underline, checkboxes, links |
| `accent-soft` | `#75CEEC` | "New Event" active-tab background, `video-15.jpg` @ (460,155) | Selected/hover backgrounds behind `accent`-colored content |
| `accent-violet` | `#7505E5` | Calendar event chip, `video-15.jpg` @ (1248,594) | Secondary accent — used sparingly, for calendar/schedule-type content, matching the reference (never used for primary buttons) |
| `success` | `#3FC97A` | Adjusted from the raw sampled mint `#89E699` (raw sample was washed out by the chart's fill opacity) | Battery/performance-good states |
| `ink` | `#12202B` | Not sampled — standard high-contrast text color against `surface`; no still shows body text darker than this | Primary text on light surfaces |
| `ink-muted` | `#4A5C68` | Derived (60% of `ink` toward `surface`) | Secondary text, captions |

**Wallpaper:** a soft-focus gradient of overlapping translucent spheres, `wallpaper-deep`
→ `wallpaper-mid` → `wallpaper-teal`, matching every still in `design/reference/`. This
is a look, not a fixed image — Aurora's actual desktop backgrounds
(`branding/backgrounds/solvionyx/`) should be regenerated to hit this exact ramp; the
current `Background.png`/`Dark BG.png` predate this analysis and were not sampled
against the concept.

**Open conflict, needs your call before I touch gschema:** `branding/gnome/01-solvionyx-ux.gschema.override`
currently sets `color-scheme='prefer-dark'`. Every UI surface in every reference still
is light (`surface` family above) — there is no dark-mode still anywhere in
`design/reference/` to derive a dark palette from. Two honest options, not a decision I
should make silently:
  - **(a)** Ship light as the default `color-scheme`, matching every reference image,
    and treat dark mode as an unstyled fallback (libadwaita's stock dark palette) until
    someone supplies dark-mode reference art.
  - **(b)** Keep `prefer-dark` as the shipped default and treat the light stills as the
    *only* validated theme, i.e., Aurora effectively ships as a light theme regardless
    of this key, and dark mode is explicitly out of scope for M1.
  In practice these land in nearly the same place (GTK theme built once, light), the
  real difference is just what the org.gnome.desktop.interface default advertises to
  apps that respect it. I'd default to (a) unless you tell me otherwise.

---

## 2. Corner radii

Visually measured as a proportion of each element's own size in the reference stills
(not pixel-exact — there's no vector source), then rounded to a usable scale:

| Token | Value | Where |
|---|---|---|
| `radius-sm` | `8px` | Small chips, tags, input fields |
| `radius-md` | `14px` | Buttons, list rows, dock icon buttons |
| `radius-lg` | `20px` | Cards/panels (Volume, Apps, Calendar widgets) |
| `radius-xl` | `28px` | Dock container itself, large modal/wizard sheets |
| `radius-window` | `12px` | Outer window frame — this one is *not* from the concept (no still shows a full window frame corner clearly enough to measure); it's GNOME 43's own default `window-radius`, kept as-is rather than invented |

---

## 3. Spacing scale

Derived the same way — proportional reading of gaps between cards/icons in `video-11.jpg`
and the Dashboard widgets still, snapped to a 4px base grid (matches GNOME/GTK convention,
avoids fighting the toolkit):

`4 · 8 · 12 · 16 · 24 · 32 · 48px`

Card internal padding reads consistently close to `20px`. Gaps between sibling cards
(Volume / Apps / Weather+Music / Performance in the Dashboard) read close to `16px`.

---

## 4. Typeface

**Pick: Inter**, verified packaged in Debian 12 bookworm main
(`fonts-inter 4.0~beta7+ds-1`, checked directly against `deb.debian.org`'s bookworm
Packages index, not assumed) — and already in `builder_v6_ultra.sh`'s package list
(line 379), so no package-list change is needed for this pick, only wiring it up as the
actual default via gschema and GTK theme CSS.

Why Inter specifically, not Cantarell (GNOME's own default, also packaged) or Roboto
(also packaged): the concept's display headlines ("Easily Customizable", "Manage your
files swiftly", "Consistant design") are a geometric grotesque with a tall x-height and
neutral, low-contrast letterforms. Cantarell is humanist (visible stroke-width
variation, warmer character) and reads noticeably different from the reference in a
side-by-side. Inter is the closest packaged match to the concept's actual letterforms
of the three.

Single family, full weight range (Inter ships 100–900), used for both UI chrome and
display headings — no second display face. Monospace (terminal, code contexts) is out
of scope for M1 and stays whatever GNOME Terminal already defaults to.

---

## 5. Dock

| Property | Value | Source |
|---|---|---|
| Position | **Bottom**, floating (not edge-attached) | Every reference still shows it bottom-center, none show left/right |
| Structure | Two separate pill containers with a gap between them, not one continuous bar | Clearly two segments in every still: left = clock/weather/menu, right = pinned apps |
| Behavior | **Always visible**, no autohide | No still shows it hidden or partially retracted |
| Icon size | ~40px visual box within the pill, `radius-md` (14px) rounding per icon | Measured proportionally against the 1920px-wide stills |
| Container | `radius-xl` (28px), `surface-raised` fill at reduced opacity (glass effect) | Matches the frosted look consistently |

**Resolved (2026-09-10).** The earlier `dock-position='LEFT'` + `autohide=true`
configuration is gone. The dock now lives in exactly one place,
`/etc/dconf/db/local.d/04-solvionyx-dock`: bottom, `dock-fixed=true`,
`autohide=false`, `intellihide=false`, 40px icons. The duplicate (and disagreeing)
copy of these keys in `01-solvionyx-ux.gschema.override` was deleted — a dconf
system database outranks a gschema default, so keeping both meant one of them was
always a lie.

Two things that were separately broken and are now fixed:

- **Dash-to-Dock was never in `enabled-extensions`.** Installing it is not enabling
  it; gnome-shell only loads what that key names. Every dock setting above had
  nothing to configure and the desktop fell back to GNOME's stock edge dash.
- **The dock's fill colour cannot come from the shell theme.** Dash-to-Dock's
  `theming.js` applies it as an inline style, which outranks every stylesheet, so
  it is set through `custom-background-color`/`background-color` in the same
  local.d file.

**Still a known gap:** the two-segment split. Dash-to-Dock is a single continuous
bar by design; reproducing the concept's two independent pills would need two
extensions pinned at the same y-position. The shipped dock is the single-bar,
bottom-centre, always-visible approximation — parallel to the
`gnome-control-center` limitation below.

---

## 6. Window decoration

The concept centers the app icon + title together in the header bar, with
minimize/maximize/close as plain monochrome outline glyphs at the far right (not
GNOME's default left-icon / center-title split, and not colored traffic lights).

**Platform constraint, stated plainly per CLAUDE.md's own rule:** this is achievable for
classic GTK3 client-side-decorated windows (this repo's own Control Center, Welcome
app, OOBE, and any future first-party app) via a custom `GtkHeaderBar` CSS + a small
custom title widget combining icon and label. It is **not** achievable for GNOME 43's
stock libadwaita apps (Files/Nautilus, Text Editor, and — as CLAUDE.md already
documents — Settings) because libadwaita's `AdwHeaderBar` compiles its own layout and
ignores this kind of theming. Concretely: our own apps can match the concept exactly;
Nautilus and friends will keep GNOME's stock left-aligned icon, centered title, no
custom icon-next-to-title treatment. This is the same category of gap as the
`gnome-control-center` limitation already in CLAUDE.md, just for window chrome instead
of the Settings app specifically.

Button layout: `button-layout='appmenu:minimize,maximize,close'` (already set in
`01-solvionyx-ux.gschema.override`) is directionally right — buttons on the right —
but needs restyling from GNOME's default circular icon buttons to the flatter outline
glyphs the concept shows. That's a GTK3 theme CSS change, not a gschema change.

---

## 7. What theming cannot reach (restated from M1's own brief, for this sign-off)

The Dashboard/widgets board, a redesigned Settings app, and Paper/Calendar/Browser/Files
are all shown in `design/reference/` but are **new applications**, not reskins — same
conclusion CLAUDE.md's M1 addendum already reached. This design language document
covers only the 14 scoped theming items (boot splash, GRUB, GDM/lock screen, GTK+shell
theme, icons, dock, launcher, About/branding). Building the Dashboard or a Settings
replacement is explicitly out of this milestone's scope, not something this file's
palette/type/spacing tokens are meant to gate.

### 7a. The Dashboard, now built (2026-09-10)

The Dashboard has since been commissioned separately and exists, so the paragraph
above is history rather than current state. It is a GNOME Shell 43 extension at
`gnome-extensions/solvionyx-dashboard@solviony.com`, not a theme change — which is
what "not a reskin" was pointing at all along.

Opened with `<Super>W` or the panel's grid button. Nine cards over three rows:

| Row | Cards | Data source |
|---|---|---|
| 1 | Clock, Volume, Performance | `GLib.DateTime`; Gvc mixer; `/proc/stat` + `/proc/meminfo` |
| 2 | Apps, Media, Battery | `Shell.AppSystem` favourites; MPRIS over D-Bus; UPower |
| 3 | Calendar, Tasks, Focus | `GLib.DateTime`; the extension's own GSettings; `org.gnome.desktop.notifications` |

Tokens applied: `radius-xl` (28px) for the sheet, `radius-lg` (20px) for cards,
20px card padding, 16px gaps, Inter — Sections 1–4 above. St's CSS engine has no
custom properties, so `stylesheet.css` writes the hex values out literally; that
file is the one place the tokens are duplicated rather than referenced.

Weather is the one card from the reference mockup that is not built. It needs a
configured location and a provider, neither of which exists on a fresh install,
so it would ship as an empty box.

Every card degrades rather than failing: no battery in a VM shows "No battery on
this system", no MPRIS player shows "Nothing playing". Card construction is
individually wrapped, so one broken source cannot take the sheet down.

---

## 8. Checklist for STEP 2 (not started — for reference once signed off)

| # | Scope item | Files | Verify by |
|---|---|---|---|
| 1 | Plymouth theme + boot splash | `branding/plymouth/` | Boot the built ISO in a VM, watch splash |
| 2 | GRUB theme | `branding/grub/Solvionyx-Aurora/` | Boot the built ISO, check GRUB menu before kernel load |
| 3 | GDM login + lock screen | new gnome-shell theme (gresource) | Log out on a built VM install, check GDM greeter + lock screen |
| 4 | GTK3 theme + shell theme | new `branding/gtk-theme/` | Open a GTK3 app (Control Center) in the built VM, compare to this doc's tokens |
| 5 | Icon theme (extend Papirus) | new `branding/icon-theme/` override folder | `gtk3-icon-browser` or just visually check the dock/launcher in the built VM |
| 6 | Dock | `branding/gnome/01-solvionyx-ux.gschema.override` + shell theme CSS | Visual check, bottom-center, always visible |
| 7 | Application launcher | shell theme CSS | Open Activities overview in the built VM |
| 8 | `/etc/os-release`, About panel, neofetch, Calamares branding | builder script + `branding/calamares/` | `cat /etc/os-release`, open About in Settings, run `neofetch`, boot the installer |

---

**Two decisions need your sign-off before I write any Step 2 code:**
1. Light `color-scheme` default vs. keeping `prefer-dark` with light-only validated theming (§1).
2. Single continuous bottom dock (achievable) vs. holding out for the two-segment split
   the concept shows (not cheaply achievable with Dash-to-Dock) (§5).

Everything else in this document I'm treating as settled by direct measurement from
the reference art and proceeding on once you give the go-ahead.
