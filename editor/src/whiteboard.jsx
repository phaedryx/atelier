// ABOUTME: The whiteboard tab's web app — mounts Excalidraw and owns the scene.
// ABOUTME: Sole writer of board.excalidraw; Swift persists what this hands over.
import React from 'react'
import { createRoot } from 'react-dom/client'
import {
  Excalidraw,
  restore,
  serializeAsJSON,
  exportToBlob,
  convertToExcalidrawElements,
  getCommonBounds,
  getSceneVersion,
} from '@excalidraw/excalidraw'
import '@excalidraw/excalidraw/index.css'

// Excalidraw fetches its fonts at runtime by URL, resolved against this. They
// are not part of the module graph, so the bundler never sees them — which is
// why vite.config.js copies them explicitly. Left unset, Excalidraw falls back
// to a CDN, and NSAllowsArbitraryLoads means that does not even fail loudly: it
// just hangs offline and renders Helvetica where Excalifont belongs.
//
// './' is the page's own directory, which is the bundle root served over
// atelier-resource://monaco/ — the same place the font copy emits into.
window.EXCALIDRAW_ASSET_PATH = './'

const post = (body) => window.webkit?.messageHandlers?.atelierWhiteboard?.postMessage(body)

// The long edge of the render. It is what a model looks at, and an unbounded
// export hands it a 4000px image for no gain.
const MAX_RENDER_EDGE = 1600
// A bound on the export, not a latency budget. See renderPng.
const RENDER_TIMEOUT_MS = 15000

let api = null
let saveTimer = null
// Which save a render belongs to. Exports are not ordered against each other, so
// a slow one can finish after a newer save; without this it would be stamped as
// matching a scene it was never rendered from.
let revision = 0

// Everything about the board that a save actually writes.
//
// `serializeAsJSON(elements, appState, {}, 'local')` runs its appState through
// Excalidraw's `cleanAppStateForExport`, which keeps exactly four keys
// (0.18.1): gridModeEnabled, viewBackgroundColor, gridSize, gridStep. Scroll,
// zoom and selection are NOT persisted, which is what makes gating on this
// signature safe rather than a way to lose the user's place.
//
// HAND-MIRRORED, and the bound on being wrong is stated rather than assumed: if
// a later Excalidraw persists a fifth appState key, a change to that key alone
// would not schedule a save. It cannot cost anything drawn — every element goes
// through `getSceneVersion` above it — so the worst case is a preference that
// does not survive a relaunch, not a lost stroke.
//
// `getSceneVersion` is `elements.reduce((acc, el) => acc + el.version, 0)` (read
// from 0.18.1's own build), and `version` is bumped on every mutation — it is
// the function Excalidraw's collaboration uses to decide a scene has moved. The
// residual is a sum that coincides: a delete of an element at version V landing
// in the same change as exactly V of bumps elsewhere. That would skip one
// debounce, not the next one, and nothing else in this file depends on it.
const saveSignature = () => {
  const appState = api.getAppState()
  return [
    getSceneVersion(api.getSceneElements()),
    appState.gridModeEnabled,
    appState.viewBackgroundColor,
    appState.gridSize,
    appState.gridStep,
  ].join('|')
}

// The signature of the last save that was scheduled or performed.
let savedSignature = null
// See `window.__whiteboardDebug` below.
let saveGateCalls = 0
let saveGateArmed = 0

// setTimeout, deliberately, and NOT requestAnimationFrame.
//
// The webview spends most of its life parked in an offscreen window, which is
// NSWindowOcclusionState-occluded — and rAF is the one thing an occluded window
// loses. Measured: setTimeout, MessageChannel, document.fonts.ready,
// canvas.toBlob and OffscreenCanvas all keep firing there; rAF does not. A
// rAF-driven debounce would stop saving the moment the tab is closed, with no
// error and no timeout — a promise that simply never settles. See
// Whiteboard.Host.
//
// **Excalidraw fires onChange for APP STATE, not only for elements** — every
// pan, every zoom step, every selection and every pointer move that changes a
// hovered id. Each one used to arm a full save, and a save is not cheap: a
// scene serialise, then a PNG export that re-fetches every asset over the
// asset scheme and base64-encodes it, then a main-actor digest re-parse of the
// whole file. Panning a board with three screenshots on it did all of that
// repeatedly for a board nobody had changed.
//
// So this compares what a save would actually write. It is the gate on
// SCHEDULING only: `saveNow()` on the agent write path calls `save()` directly
// and is deliberately not gated, because that path has just changed the scene
// and must persist it whatever any comparison says.
const scheduleSave = () => {
  saveGateCalls += 1
  const signature = saveSignature()
  if (signature === savedSignature) return
  saveGateArmed += 1
  savedSignature = signature
  if (saveTimer) clearTimeout(saveTimer)
  saveTimer = setTimeout(save, 800)
}

// The harness's seam onto this module, and the ONLY thing here that exists for a
// test rather than for the app.
//
// Two things it has to give, and neither is reachable otherwise. `api` and
// `scheduleSave` are module-scoped in a bundle, so an injected script cannot see
// them — a harness driving `api.updateScene` to pan the board gets a
// ReferenceError, which its `callJS` reports as a string nobody reads. And the
// gate's counters separate "Excalidraw never fired onChange" from "the gate
// declined": without them "a pan posts no save" passes just as well with the
// gate deleted, so it would assert nothing and would go on passing forever.
//
// Same argument as `ProcessCompose.Settings.resolveBinary(searchPaths:)`, which
// took an injection point into production because declining it left resolution
// unassertable on any host. A save gate that silently stops saving is lost work,
// so it has to be possible to watch it work.
window.__whiteboardDebug = {
  api: () => api,
  gate: () => JSON.stringify({ calls: saveGateCalls, armed: saveGateArmed }),
}

// FileReader, not a String.fromCharCode loop over the bytes: a pasted screenshot
// is megabytes and the loop is quadratic in practice. Both work occluded; this
// one is also what the asset path already uses to get its base64.
const toDataURL = (blob) =>
  new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result)
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(blob)
  })

// Reads each asset back and re-inlines it as a real data URL, FOR THE EXPORT
// CALL ONLY.
//
// An asset-scheme image taints the export canvas: Excalidraw constructs its
// `Image` with no `crossOrigin`, so exportToBlob fails outright with
// SecurityError — the whole render, not just the image. Measured against 0.18.1.
// The nasty part is that it is invisible in the session the image is pasted in,
// because a fresh paste is already a data: URL; it appears only after a relaunch,
// when the board rebuilds its files map from assets/.
//
// Needs Access-Control-Allow-Origin on Whiteboard.AssetSchemeHandler's response
// or the fetch fails first. Neither half works alone.
//
// The bytes reach a canvas and nowhere else. board.excalidraw still gets {}.
const inlineFiles = async (files) => {
  const out = {}
  for (const [id, file] of Object.entries(files || {})) {
    if (typeof file.dataURL === 'string' && file.dataURL.startsWith('data:')) {
      out[id] = file
      continue
    }
    // Per file, so one unreadable asset costs its own image and not the whole
    // render. Without this a single failed fetch throws out of the export, and
    // because every later save re-fetches the same file the board would report
    // "stale" for the rest of the session with nothing naming the cause.
    try {
      const blob = await (await fetch(file.dataURL)).blob()
      out[id] = { ...file, dataURL: await toDataURL(blob) }
    } catch (e) {
      console.error('whiteboard: could not inline asset', id, String(e))
    }
  }
  return out
}

// Renders the board and hands it to Swift under the revision it came from.
//
// Three things here are load-bearing:
//
// 1. NO requestAnimationFrame anywhere on this path. The webview spends most of
//    its life parked in an occluded offscreen window, where rAF never fires —
//    and exportToBlob does not await one, which is the only reason a board with
//    no tab open can be rendered at all. See Whiteboard.Host.
// 2. The timeout is a Promise.race on setTimeout, which does fire occluded. It
//    exists for exactly the failure mode above: a promise that never settles has
//    no error and no timeout of its own, so without this a wedged export would
//    leave the render permanently stale with nothing said anywhere.
// 3. The revision guard, checked here and again on the Swift side.
const renderPng = async (rev) => {
  // An empty board has no picture worth keeping, and the digest says "empty"
  // rather than pointing at one.
  if (!api || api.getSceneElements().length === 0) return
  try {
    const files = await inlineFiles(api.getFiles())
    const blob = await Promise.race([
      exportToBlob({
        elements: api.getSceneElements(),
        appState: { ...api.getAppState(), exportBackground: true },
        files,
        maxWidthOrHeight: MAX_RENDER_EDGE,
        mimeType: 'image/png',
      }),
      new Promise((_, reject) =>
        setTimeout(
          () => reject(new Error(`export did not finish within ${RENDER_TIMEOUT_MS}ms`)),
          RENDER_TIMEOUT_MS
        )
      ),
    ])
    if (rev !== revision) return
    const bitmap = await createImageBitmap(blob)
    const dataURL = await toDataURL(blob)
    post({
      action: 'render',
      rev: String(rev),
      ok: 'true',
      width: String(bitmap.width),
      height: String(bitmap.height),
      data: dataURL.slice(dataURL.indexOf(',') + 1),
    })
  } catch (e) {
    console.error('whiteboard: png export failed', e)
    post({ action: 'render', rev: String(rev), ok: 'false', reason: String(e) })
  }
}

// File ids whose bytes have already been posted to Swift this session.
//
// Without it, save()'s loop re-posted the base64 of EVERY image pasted this
// session on EVERY 800ms save, and Bridge rewrote each to disk — so a board
// with several screenshots paid megabytes of bridge traffic per edit, forever.
//
// Safe as a plain Set because a fileId is a SHA-1 of the bytes — Excalidraw's
// own convention, and the one Whiteboard.Capture.fileID follows deliberately so
// a pasted and a captured image are named by one rule. The name is therefore
// content-addressed: "already written" cannot go stale for the same id, because
// the same id can never mean different bytes.
//
// Correctness does NOT rest on the write having succeeded, which is the thing
// to check before touching this. The page never reads back from assets/ in the
// session it pasted in: Excalidraw keeps the image in its own files map as the
// data: URL it already has, the export path re-inlines from that same map
// (inlineFiles skips anything already `data:`), and assets/ is only read on the
// NEXT mount, by savedFiles(). So a skipped re-post costs nothing this session
// even if the write failed, and a genuinely lost asset is a board relaunched
// after a failed disk write — which is what that failure means either way.
//
// What it does give up, stated rather than hidden: a failed write is no longer
// retried by the next save. That retry was an accident of the loop rather than
// a policy, and nothing recoverable is lost by it — Store.writeAsset fails
// either with unsafeName, which is deterministic and would fail identically
// every 800ms forever, or because the disk write failed, which re-posting
// megabytes on a timer does not fix. Both are logged.

// The one place a board asset's MIME type and its file extension are related,
// read in BOTH directions: save() turns a pasted file's mimeType into the
// extension it lands under in assets/, and savedFiles() turns that extension
// back into the mimeType Excalidraw is handed on the next mount.
//
// One table because it used to be two, and they disagreed. save() derived an
// extension by taking the half of the MIME type after the slash, so
// `image/svg+xml` became the extension `svg+xml` — a name
// `Whiteboard.Store.isSafeComponent` refuses, so `writeAsset` threw `unsafeName`
// and only logged, while `writtenAssets` had already marked the id written so no
// later save retried it. A pasted SVG showed on the board for the session and was
// gone after a relaunch, and the read half here had expected `svg` all along. Do
// not derive an extension from a MIME type again: a media type is not a file name.
//
// The vocabulary is Excalidraw's own image table (`MIME_TYPES`, 0.18.1), so
// anything it will accept as a paste has an extension here and the refusal below
// is unreachable rather than merely unlikely.
//
// THERE IS A THIRD READER, IN SWIFT: `Whiteboard.AssetSchemeHandler.mimeTypes`
// turns the extension a file landed under back into the `Content-Type` it is
// served with. It was written independently and knew only png/jpg/gif/svg/webp,
// so the four entries below that it lacked — bmp, ico, avif, jfif — were served
// as `application/octet-stream` and re-inlined under the wrong type after a
// relaunch. A scheme handler answers a network request, so there is no op for
// this vocabulary to travel on the way a `captionKey` does: it is hand-mirrored,
// `WhiteboardAssetSchemeHandlerTests` pins the whole set, and a change here is a
// change there.
const assetExtensions = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/gif': 'gif',
  'image/svg+xml': 'svg',
  'image/webp': 'webp',
  'image/bmp': 'bmp',
  'image/x-icon': 'ico',
  'image/avif': 'avif',
  'image/jfif': 'jfif',
}

// The same table read the other way, plus `jpeg` — a second spelling of an entry
// rather than an entry of its own, and already tolerated here before this table
// existed.
const assetMimeTypes = {
  ...Object.fromEntries(
    Object.entries(assetExtensions).map(([mime, ext]) => [ext, mime])
  ),
  jpeg: 'image/jpeg',
}

const writtenAssets = new Set()

const save = () => {
  if (!api) return
  // Nothing is pending once a save runs, however it was reached. This is what
  // lets `__whiteboardFlush` tell a pending save from a timer that already fired.
  //
  // **Cancelled, not only forgotten.** An onChange can arm the debounce between
  // `saveNow()` clearing it and its `save()` running. Nulling the handle alone
  // orphaned that timer — nothing could clear it any more — and it fired 800ms
  // later as a second, redundant save of a scene this one already wrote. The
  // harness's "an agent write costs exactly one save" caught it, about one run
  // in two.
  if (saveTimer) clearTimeout(saveTimer)
  saveTimer = null
  const rev = ++revision
  // Whatever brought us here, this is now what is on disk. At a debounce fire
  // scheduleSave has already recorded it; this is for `saveNow()`, which is
  // ungated and would otherwise leave the gate one write behind — costing a
  // redundant full save 800ms after every agent write, when Excalidraw's own
  // onChange for that write arrived.
  savedSignature = saveSignature()
  const files = api.getFiles() || {}

  // Image bytes are written to assets/ and kept out of the scene file — the
  // same separation Excalidraw's own `files` map makes. Inlining them would put
  // base64 image data in the file PR 2's digest is generated from.
  for (const [id, file] of Object.entries(files)) {
    if (writtenAssets.has(id)) continue
    // No comma means an asset-scheme URL rather than bytes: a file already in
    // assets/, rebuilt by savedFiles() on reload or placed by the capture arm.
    // There is nothing to write, and this predates the skip above — do not fold
    // the two together, they refuse for different reasons.
    const comma = file.dataURL.indexOf(',')
    if (comma < 0) continue
    const ext = assetExtensions[file.mimeType || 'image/png']
    if (!ext) {
      // Nothing in the vocabulary names this, and guessing is what put an
      // unwritable name on disk before. Marked written for the reason stated
      // above: the refusal is deterministic, so retrying it every 800ms for the
      // life of the session fixes nothing and says it a thousand times.
      console.error('whiteboard: no file extension for asset type', file.mimeType)
      writtenAssets.add(id)
      continue
    }
    post({ action: 'saveAsset', id, ext, data: file.dataURL.slice(comma + 1) })
    writtenAssets.add(id)
  }

  // An EMPTY files map, deliberately. serializeAsJSON inlines every file an
  // image element references as a base64 data URL, so passing `files` here puts
  // the bytes straight into board.excalidraw — which is the thing assets/ exists
  // to prevent, and what would later blow an agent's context when the digest is
  // generated from this file. The bytes were just written to assets/ above, and
  // Whiteboard.Host hands them back as asset-scheme URLs on the next load.
  post({
    action: 'save',
    rev: String(rev),
    scene: serializeAsJSON(api.getSceneElements(), api.getAppState(), {}, 'local'),
  })

  // Deliberately not awaited, and deliberately after the scene post rather than
  // folded into it.
  //
  // Coupling the scene write to the export would put the board's only
  // persistence guarantee behind a promise that has a documented way of never
  // settling. Kept apart, the worst an export can do is leave the render stale —
  // which is a state the digest already reports in words.
  renderPng(rev)
}

// Saves now whatever the debounce is still holding. Called by Whiteboard.Host
// when the app quits: without it the last 800ms of a user's drawing never
// reached disk.
//
// Synchronous on purpose. `save()` posts the scene before it returns, and Swift
// waits for this call's reply on the same connection, so the scene is already
// with the bridge when the reply arrives. The render is NOT waited for. A
// moment-old picture is a state the digest already reports, and quitting must
// not wait on an export that has a documented way of never settling.
//
// Two triggers: a debounce still pending, or a scene that differs from the last
// save because onChange never fired for it. The second is the case `saveNow`'s
// comment worries about for an occluded window.
window.__whiteboardFlush = () => {
  if (!api) return false
  if (!saveTimer && saveSignature() === savedSignature) return false
  if (saveTimer) clearTimeout(saveTimer)
  save()
  return true
}

// The saved scene reaches Excalidraw as `initialData`, which is the prop it is
// for — NOT as an updateScene call from the excalidrawAPI callback.
//
// That callback fires while the component is still mounting, and a scene pushed
// in from there is discarded by Excalidraw's own initialization a moment later:
// the board comes up empty, with no error anywhere. Verified against 0.18.1.
//
// `restore` normalizes what was parsed — filling defaults and migrating older
// shapes — so a board saved by one Excalidraw version still opens under the
// next. A scene that will not parse must not stop the board mounting: an empty
// canvas the user can draw on beats a blank pane.
function savedScene() {
  if (!window.__whiteboardInitialScene) return null
  try {
    return restore(JSON.parse(window.__whiteboardInitialScene), null, null)
  } catch (e) {
    console.error('whiteboard: unreadable saved scene', e)
    return null
  }
}

// Rebuilds the files map from what Whiteboard.Host found in assets/.
//
// Excalidraw takes each file's bytes through `dataURL`, but it uses the value
// as an image source — so an asset-scheme URL serves the same purpose without
// any of the bytes travelling through JavaScript. That is what keeps a board
// with a dozen screenshots from injecting tens of megabytes of base64 at
// document start.
function savedFiles() {
  const base = window.__whiteboardAssetBase
  const names = window.__whiteboardAssets || []
  if (!base || !names.length) return {}
  const files = {}
  for (const name of names) {
    const dot = name.lastIndexOf('.')
    if (dot <= 0) continue
    const id = name.slice(0, dot)
    const ext = name.slice(dot + 1).toLowerCase()
    files[id] = {
      id,
      // `assetExtensions` read back — `image/svg` is not a media type and
      // Excalidraw does not accept one, so an SVG asset has to return as
      // `image/svg+xml` or the image is lost on reload. The fallback is
      // tolerance for a name already on disk that the table does not know, not
      // a second derivation rule: nothing writes one any more.
      mimeType: assetMimeTypes[ext] || `image/${ext}`,
      dataURL: base + name,
      created: Date.now(),
    }
  }
  return files
}

const restored = savedScene()
const initialData = restored
  ? { ...restored, files: { ...savedFiles(), ...(restored.files || {}) } }
  : null

function Board() {
  return React.createElement(Excalidraw, {
    initialData,
    excalidrawAPI: (instance) => {
      api = instance
      window.whiteboardReady = true
    },
    onChange: scheduleSave,
  })
}

createRoot(document.getElementById('board')).render(React.createElement(Board))

// ---------------------------------------------------------------------------
// The agent write path.
//
// Swift validates and normalizes the vocabulary (box / note / text / arrow,
// positions, colours, ids); this half EXPANDS, by calling Excalidraw's own
// `convertToExcalidrawElements`. Nothing here hand-writes `seed`,
// `versionNonce`, `groupIds` or `boundElements` — that is the whole reason the
// split falls here.
//
// Reached with `callAsyncJavaScript`, NOT `evaluateJavaScript`: the latter does
// not await a returned promise, it hands back the promise object itself, which
// reads as success the instant it is called. Arguments arrive as real JS values
// through that call's own marshalling, so there is no interpolation and no
// base64 — the quoting problem `Whiteboard.Host.initialSceneScript` solves for a
// document-start script does not arise here.

// The live element ids, and where the next unpositioned element should go.
//
// Read from the PAGE and never from board.excalidraw, because the file lags the
// page by the 800ms save debounce: an agent that adds a box and then updates it
// would otherwise be refused for naming an id that is plainly on the board.
//
// The layout travels with the ids because Swift cannot compute it — a board's
// extent is live state — and because both are answers to the same instant.
// imageIDs rides along because a CAPTION belongs on an image and nowhere else,
// and Swift cannot tell one element from another — it never reads the scene. It
// is a subset of ids, not a replacement for it: Whiteboard.Write still checks
// membership of ids first, so an id that is on neither list is reported as
// unknown rather than as the wrong kind.
// The board's bounding box, or null for an empty board.
//
// getCommonBounds is Excalidraw's OWN bounds maths, and it is used here in
// place of the min/max over `x` and `y + height` this used to do. The two
// disagree for exactly the elements whose drawn extent is not their x/y/w/h:
// an arrow's real span comes from its `points`, and a rotated element's from
// its angle. The naive version therefore reported a board SHORTER than what is
// drawn on it, and the number it feeds — `nextY`, where the next unpositioned
// element goes — is one where reading short means dropping an element on top of
// something already there. Invisible in the digest, since both sets of
// coordinates read exactly as asked, and wrong only in the picture.
//
// Non-finite results are refused rather than passed on: `Whiteboard.Host`
// cannot encode a non-finite Double without killing the app (see
// `Write.parsePosition`), and a board that cannot be measured is one this
// answers `null` for, the same as no board at all.
const boardBounds = (els) => {
  if (!els.length) return null
  const [minX, minY, maxX, maxY] = getCommonBounds(els)
  if (![minX, minY, maxX, maxY].every(Number.isFinite)) return null
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY }
}

// Clearance under the board's own extent, matching `Write.layoutGap`. The two
// are separate spellings of one number because neither end can import the
// other's; they are named in both files so a change to one finds the other.
const BOARD_GAP = 60
// Where a label stops widening and starts wrapping, matching `Write.maxBoxWidth`
// — the fallback only, since every label carries its own. See `wrapWidthOf`.
const MAX_BOX_WIDTH = 400

// One element's rectangle, as the scene really holds it.
//
// `x`/`y`/`width`/`height` rather than getCommonBounds: this is what
// `whiteboard_update` takes as `at` and what the layout maths on the Swift side
// reasons in, so it must be the element's OWN frame. The board's extent above
// is the other question and uses the other maths.
const rectOf = (el) => ({
  x: el.x,
  y: el.y,
  width: el.width || 0,
  height: el.height || 0,
})

// The geometry half of every write's answer: what each named element really
// became, and how big the board now is.
//
// **Read back off the scene AFTER the write, never off the op that was sent.**
// That is the rule the ids already follow — "the ids actually stored, not the
// ids asked for" — and it is what makes the sizing boundary honest. Swift
// decides a box's size from a measurement taken moments earlier; if that
// measurement was ever wrong, Excalidraw grows the container at conversion time
// and THIS reports the grown rect. A wrong measurement is visible in the answer
// instead of being a box that silently does not match what the agent was told.
//
// A bound label is left out for the same reason it is left out of `ids`: it is
// not an element of the vocabulary this tool answers in, and its geometry is
// Excalidraw's to own.
const sceneAnswer = (ids) => {
  const els = api ? api.getSceneElements() : []
  const wanted = new Set(ids)
  const rects = {}
  for (const el of els) {
    if (!wanted.has(el.id)) continue
    if (![el.x, el.y].every(Number.isFinite)) continue
    rects[el.id] = rectOf(el)
  }
  const board = boardBounds(els)
  return {
    rects,
    ...(board ? { board, nextY: board.y + board.height + BOARD_GAP } : {}),
  }
}

window.__whiteboardState = () => {
  if (!api) return null
  const els = api.getSceneElements()
  if (!els.length) return { ids: [], imageIDs: [], originX: 100, nextY: 100 }
  const board = boardBounds(els)
  // **An unmeasurable board is answered as NO ANSWER, never as an empty one.**
  // Those two are very different facts on this end: the empty answer carries
  // `ids: []`, and reporting that for a board with elements on it would have
  // `whiteboard_update` refuse a real id as unknown while the digest lists it.
  // `Host.decodeLiveState` turns a missing answer into `.notReady`, which says
  // it is safe to retry — and it is, because nothing has been written.
  if (!board) return null
  return {
    ids: els.map((el) => el.id),
    imageIDs: els.filter((el) => el.type === 'image').map((el) => el.id),
    originX: board.x,
    nextY: board.y + board.height + BOARD_GAP,
    // Every element's own rectangle, as VALIDATION INPUT rather than as an
    // answer. A caller placing something relative to an element already on the
    // board has to know where that element is before it can decide anything,
    // and the geometry a write returns describes only what that write just did
    // — a whole call too late. Bound labels are included: they are elements of
    // the scene, and leaving them out would make this disagree with `ids`.
    rects: Object.fromEntries(
      els
        .filter((el) => [el.x, el.y].every(Number.isFinite))
        .map((el) => [el.id, rectOf(el)])
    ),
  }
}

// How big a label really is, answered by the only thing that can measure it.
//
// **Swift cannot measure text and this page does not measure it either — the
// CONVERTER does.** `convertToExcalidrawElements` creates a labelled container
// with `width === undefined` at 0x0 and then runs Excalidraw's own
// `redrawTextBoundingBox` over it, which sees a negative available width, so
// `wrapText` returns the label unwrapped, measures it, and grows the container
// to `ceil(metrics.width) + 10` by `ceil(metrics.height) + 10` (measured
// against 0.18.1: data/transform.ts, element/textElement.ts). So a natural size
// is what Excalidraw gives for free when width and height are simply left off.
//
// Doing it this way rather than with `canvas.measureText` is not a preference.
// A hand-rolled measurement would have to reproduce Excalidraw's font string,
// its line height, its `normalizeText`, its tokenizer and its padding, and
// every one of those it got wrong would produce a box whose size disagrees with
// the text drawn in it — which reads perfectly well in the digest and is wrong
// only in the picture. Measuring THROUGH the converter inherits all of it,
// including whatever it does with a newline, for free and by construction.
//
// Two passes, because a natural width is unbounded and a paragraph would
// otherwise draw a box a thousand pixels wide. Anything wider than `maxWidth`
// is converted a second time at exactly that width, where the same
// `redrawTextBoundingBox` wraps the label and grows the height to fit it.
//
// `document.fonts.ready` is awaited first: measuring before Excalifont has
// loaded measures a fallback font, and every box on the board would be sized
// for a face it is not drawn in.
window.__whiteboardMeasure = async (req) => {
  if (!api) return null
  await document.fonts.ready
  const labels = req?.labels || []
  const sizes = {}
  if (!labels.length) return { sizes }

  // Keyed by the caller's own ids, never by position in the converted array:
  // the converter appends a bound text element per container, so output order
  // is not input order, and a size handed to the wrong element is a box that
  // fits a label it does not carry.
  // **A label with no `maxWidth` still wraps.** Swift always sends one, so a
  // label arriving without it is a protocol error — but the failure mode of
  // reading it as "no limit" is a box a thousand pixels wide, silently, which is
  // the thing the clamp exists to prevent. `MAX_BOX_WIDTH` is a second spelling
  // of `Write.maxBoxWidth` for the same reason `BOARD_GAP` is one of
  // `Write.layoutGap`: neither end can import the other's, so both are named.
  const wrapWidthOf = (label) =>
    Number.isFinite(label.maxWidth) && label.maxWidth > 0 ? label.maxWidth : MAX_BOX_WIDTH

  const sizeByID = (skeletons) => {
    const out = {}
    for (const el of convertToExcalidrawElements(skeletons, { regenerateIds: false })) {
      if (el.containerId) continue
      out[el.id] = { width: el.width, height: el.height }
    }
    return out
  }

  const boxed = labels.filter((l) => l.boxed)
  if (boxed.length) {
    const natural = sizeByID(
      boxed.map((l) => ({ type: 'rectangle', id: l.id, label: { text: l.text } }))
    )
    // Per label, because a caller that supplied a width needs ITS label wrapped
    // at that width — the height it gets back is the height of the box it asked
    // for, and a height measured against a wrap that never happens draws a box
    // too short for the words inside it.
    const tooWide = boxed.filter(
      (l) => natural[l.id] && natural[l.id].width > wrapWidthOf(l)
    )
    const wrapped = tooWide.length
      ? sizeByID(
          tooWide.map((l) => ({
            type: 'rectangle',
            id: l.id,
            width: wrapWidthOf(l),
            label: { text: l.text },
          }))
        )
      : {}
    for (const l of boxed) {
      const size = wrapped[l.id] || natural[l.id]
      if (size) sizes[l.id] = size
    }
  }

  // A bare text element is its own words and has no container to grow, so it is
  // measured as itself and never wrapped — the converter's `text` case runs
  // `measureText` directly. Its size is not sent back to the board; Swift wants
  // it only so that an element placed BELOW a hand-placed text element clears
  // it, which is the one thing the old fixed-size layout could not do.
  const bare = labels.filter((l) => !l.boxed)
  if (bare.length) {
    Object.assign(sizes, sizeByID(bare.map((l) => ({ type: 'text', id: l.id, text: l.text }))))
  }
  return { sizes }
}

// Excalidraw stores a container's label as a SEPARATE text element carrying
// `containerId`, not as a field on the shape — the same join
// Whiteboard.SceneLoad.labels makes when reading. So updating a box's text
// means finding that child, and updating a bare text element means changing the
// element itself.
const nonce = () => Math.floor(Math.random() * 2 ** 31)

// Where an arrow between two shapes actually starts and ends.
//
// Excalidraw binds an arrow to its endpoints but DOES NOT move it to them.
// MEASURED against 0.18.1: an arrow handed (0,0) with both bindings resolved
// stays at (0,0) with a stub 100px segment — correctly bound in the data model
// and visibly pointing nowhere near the two shapes it claims to connect. The
// digest would report `n1 -> n2` and the picture would disagree, which is the
// worst shape a board can be in, since the two halves of the read path are
// supposed to corroborate each other.
//
// So geometry is computed here rather than in Swift, and that is not a split of
// convenience: an arrow may name an endpoint already on the board, whose
// position Swift has no way to know. The page does.
const edgePoints = (a, b) => {
  const ca = { x: a.x + (a.width || 0) / 2, y: a.y + (a.height || 0) / 2 }
  const cb = { x: b.x + (b.width || 0) / 2, y: b.y + (b.height || 0) / 2 }
  const dx = cb.x - ca.x
  const dy = cb.y - ca.y
  // The dominant axis decides which pair of faces to join, which is what makes
  // a left-to-right row of boxes join side-to-side rather than corner-to-corner.
  if (Math.abs(dx) >= Math.abs(dy)) {
    const sx = dx >= 0 ? a.x + (a.width || 0) : a.x
    const ex = dx >= 0 ? b.x : b.x + (b.width || 0)
    return { start: { x: sx, y: ca.y }, end: { x: ex, y: cb.y } }
  }
  const sy = dy >= 0 ? a.y + (a.height || 0) : a.y
  const ey = dy >= 0 ? b.y : b.y + (b.height || 0)
  return { start: { x: ca.x, y: sy }, end: { x: cb.x, y: ey } }
}

// Re-runs edgePoints for every arrow attached to something that just moved.
//
// Excalidraw binds an arrow but never MOVES it — the same measured behaviour
// the add path works around. So moving a bound box leaves its arrow where it
// was: still bound in the data model, so the digest goes on reporting
// `n1 -> n2` quite correctly, while the picture shows an arrow pointing at
// empty space. The two halves of the read path are supposed to corroborate
// each other, so this is worse than either being wrong alone.
const reflowArrowsTouching = (elements, movedIDs) => {
  const byID = new Map(elements.map((el) => [el.id, el]))
  return elements.map((el) => {
    if (el.type !== 'arrow') return el
    const from = el.startBinding?.elementId
    const to = el.endBinding?.elementId
    if (!from || !to) return el
    if (!movedIDs.has(from) && !movedIDs.has(to)) return el
    const a = byID.get(from)
    const b = byID.get(to)
    if (!a || !b) return el
    const { start, end } = edgePoints(a, b)
    return {
      ...el,
      x: start.x,
      y: start.y,
      points: [
        [0, 0],
        [end.x - start.x, end.y - start.y],
      ],
      version: (el.version || 1) + 1,
      versionNonce: nonce(),
    }
  })
}

// Clears bindings that name an element being removed.
//
// Deleting a box leaves any arrow attached to it holding
// startBinding.elementId for an element that no longer exists. The reader
// takes that straight into the digest, which then prints an arrow whose
// endpoint id appears nowhere else on the board — the digest lying, which is
// the one thing this feature is organized around not doing. Clearing the
// binding is also Excalidraw's own semantics: the arrow survives, unattached.
// The digest then renders it as an unbound arrow, which is true.
//
// **And the other direction: a deleted ARROW is struck from the boxes it
// joined.** A box lists every arrow bound to it in its own `boundElements`, so
// deleting the arrow alone left its id there. Excalidraw's `restore` repairs
// that on the next mount (measured, 0.18.1), so the stale entry lived only on
// disk and in memory until a reload — nothing in Swift reads `boundElements` —
// but board.excalidraw is the file every reader trusts, and "until the next
// relaunch" is not a bound on how long it says something false.
const unbindFrom = (elements, goneIDs) =>
  elements.map((el) => {
    const bound = el.boundElements || []
    const keptBound = bound.filter((b) => !goneIDs.has(b?.id))
    const lostStart = el.type === 'arrow' && goneIDs.has(el.startBinding?.elementId)
    const lostEnd = el.type === 'arrow' && goneIDs.has(el.endBinding?.elementId)
    if (!lostStart && !lostEnd && keptBound.length === bound.length) return el
    return {
      ...el,
      ...(el.type === 'arrow'
        ? {
            startBinding: lostStart ? null : el.startBinding,
            endBinding: lostEnd ? null : el.endBinding,
          }
        : {}),
      ...(el.boundElements ? { boundElements: keptBound } : {}),
      version: (el.version || 1) + 1,
      versionNonce: nonce(),
    }
  })

// The text element BOUND to a container, or null.
//
// Deliberately not the element itself when that element is a bare `text`: a
// bare text element IS its own words, so it has nothing hanging off it to drag
// when it moves. textTargetFor below is the other question — "what does `text`
// write to" — and the two only coincide for a labelled shape.
const boundLabelOf = (elements, element) => {
  const boundID = (element.boundElements || []).find((b) => b.type === 'text')?.id
  return (boundID && elements.find((el) => el.id === boundID)) || null
}

const textTargetFor = (elements, element) =>
  element.type === 'text' ? element : boundLabelOf(elements, element)

// Shifts a container's bound label by the same delta the container just moved.
//
// Excalidraw positions a label when it CREATES it and never again — measured
// against 0.18.1: moving four labelled containers by (+1000,+1000) through
// updateScene left all four labels at their original absolute coordinates. That
// is exactly the "binds but never moves" behaviour reflowArrowsTouching already
// works around, applied to labels: the label keeps its containerId, so the
// digest goes on reporting the box as carrying its words quite correctly, while
// the picture shows the text floating where the box used to be. Worse than
// either half being wrong alone, because the two halves of the read path exist
// to corroborate each other.
//
// SHIFTED BY THE DELTA, never recomputed from the container. Recomputing means
// reimplementing Excalidraw's own per-shape inscribed-rect maths, which it does
// not export — and measured, that maths is not plain centring: an ellipse insets
// its label (offset 90.218 where centring gives 90.0), and a diamond constrains
// the label's WRAP WIDTH instead (99.4px of a 240px diamond against 229px of a
// 240px rectangle). A delta needs to know none of it, and so stays right for
// every shape, every wrap and every verticalAlign. The same rule the add arm
// states for bindings: nothing here hand-writes geometry Excalidraw owns.
const shiftLabel = (element, dx, dy) => ({
  ...element,
  x: (element.x || 0) + dx,
  y: (element.y || 0) + dy,
  version: (element.version || 1) + 1,
  versionNonce: nonce(),
})

// The mermaid diagram types the converter expands into real elements.
//
// Everything else — pie, gantt, mindmap, journey — is rendered by mermaid
// itself and arrives as ONE image skeleton, which is the documented and wanted
// behaviour. The problem this table exists for is that a type IN this set can
// arrive the same way: parseMermaid wraps each per-type parser in a try/catch
// and falls back to convertSvgToGraphImage on a throw (measured,
// mermaid-to-excalidraw 2.2.2, parseMermaid.js), logging to the page's console
// and telling its caller nothing. So a flowchart whose parser trips lands as a
// flat picture while the tool's own description promises editable boxes, and
// the answer says "Added 1 element".
//
// Keyed on the keyword an author writes rather than on mermaid's internal
// diagram type, because this is read from the definition text before anything
// has parsed it.
const expandableMermaidKeywords = new Set([
  'graph',
  'flowchart',
  'flowchart-v2',
  'sequencediagram',
  'classdiagram',
  'erdiagram',
  'statediagram',
  'statediagram-v2',
])

// The diagram keyword a definition declares, or null when it cannot be read
// with confidence.
//
// Deliberately conservative: this only ever decides whether to ADD a warning,
// so a definition whose shape is not recognised says nothing rather than
// guessing. Skips `---` frontmatter, `%%` comments and `%%{init}%%` directives,
// which are the three things that legally precede the keyword.
const mermaidKeyword = (definition) => {
  const lines = String(definition || '').split('\n')
  let inFrontmatter = false
  for (const line of lines) {
    const trimmed = line.trim()
    if (!trimmed) continue
    if (trimmed === '---') {
      inFrontmatter = !inFrontmatter
      continue
    }
    if (inFrontmatter || trimmed.startsWith('%%')) continue
    // `graph LR;` and `stateDiagram-v2` alike: the keyword runs up to the first
    // space, semicolon or colon.
    const word = trimmed.split(/[\s;:]/)[0]
    return word ? word.toLowerCase() : null
  }
  return null
}

// A write has landed, so save NOW rather than waiting for onChange.
//
// `onChange` is Excalidraw's, and whether it fires for a programmatic
// `updateScene` in an OCCLUDED window is not a promise this feature may rest
// on — an occluded window loses requestAnimationFrame, and a save that silently
// stops happening whenever the tab is closed is precisely the failure this whole
// design is built around. Calling save() directly depends on nothing.
//
// The setTimeout(0) hop is for the other half of the same worry: `updateScene`
// is not documented to commit its scene store synchronously, and a save() called
// in the same tick could serialize the scene as it was BEFORE the write —
// answering the agent with real ids that never reach disk. setTimeout fires
// occluded (measured); rAF does not, and must never appear on this path.
//
// The pending debounced save is cleared first, so one write costs one save and
// one export rather than a second redundant render 800ms later.
const saveNow = () =>
  new Promise((resolve) => {
    if (saveTimer) clearTimeout(saveTimer)
    setTimeout(() => {
      save()
      resolve()
    }, 0)
  })

window.__whiteboardApply = async (op) => {
  if (!api) return { ok: false, reason: 'the whiteboard page has not finished mounting' }
  try {
    const existing = api.getSceneElements()

    if (op.kind === 'add') {
      const byID = new Map(existing.map((el) => [el.id, el]))
      const batchIDs = new Set(op.elements.map((el) => el.id))

      // An arrow may name an endpoint that is ALREADY on the board rather than
      // one created beside it — "connect the two boxes you can see" is the
      // obvious agent move. convertToExcalidrawElements binds only within the
      // array it is handed, so such an arrow arrives with startBinding and
      // endBinding both null: drawn, floating, and attached to nothing.
      // MEASURED against 0.18.1, and silent — the call succeeds and the arrow
      // is really on the board, just not connected to anything.
      //
      // So the referenced elements are carried INTO the array, and Excalidraw
      // computes the binding itself. Nothing here hand-writes a binding.
      const carried = []
      for (const el of op.elements) {
        for (const ref of [el.start?.id, el.end?.id]) {
          if (ref && !batchIDs.has(ref) && byID.has(ref) && !carried.some((c) => c.id === ref)) {
            carried.push(byID.get(ref))
          }
        }
      }

      // **An endpoint that does not resolve refuses the WHOLE op**, the rule
      // the update arm's missing label target already states, and for the same
      // reason: an arrow handed to the converter naming nothing arrives with
      // startBinding and endBinding both null — drawn, floating and attached
      // to nothing, exactly as measured above — and the call answered `ok`
      // with its id, so the digest reported an arrow the agent believed was
      // connected.
      //
      // Swift already refuses an endpoint that is not on the board, but it
      // reads `live.ids` in a SEPARATE `liveState()` call before this one:
      // between the two, a user or another agent can delete the very box the
      // arrow names. This page holds the only copy of the truth at write time,
      // which is why the check belongs here as well rather than only there.
      const resolve = (id) => byID.get(id) || op.elements.find((c) => c.id === id) || null
      const unresolved = []
      for (const el of op.elements) {
        if (el.type !== 'arrow') continue
        for (const ref of [el.start?.id, el.end?.id]) {
          if (ref && !resolve(ref) && !unresolved.includes(ref)) unresolved.push(ref)
        }
      }
      // `unknown` rather than `reason`: these are ids, and Whiteboard.Host
      // turns that key into the refusal that names each one and points at
      // read_whiteboard. Nothing below this line runs, so the scene is
      // untouched.
      if (unresolved.length) return { ok: false, unknown: unresolved }

      // Arrow geometry, resolved against whatever the endpoints really are —
      // in this batch or already on the board. See edgePoints.
      const positioned = op.elements.map((el) => {
        if (el.type !== 'arrow' || !el.start?.id || !el.end?.id) return el
        const a = resolve(el.start.id)
        const b = resolve(el.end.id)
        const { start, end } = edgePoints(a, b)
        return {
          ...el,
          x: start.x,
          y: start.y,
          points: [
            [0, 0],
            [end.x - start.x, end.y - start.y],
          ],
        }
      })

      const converted = convertToExcalidrawElements([...carried, ...positioned], {
        regenerateIds: false,
      })
      const convertedByID = new Map(converted.map((el) => [el.id, el]))
      // Only the batch's own elements are new. A carried element is already on
      // the board and must not be added a second time.
      const fresh = converted.filter(
        (el) => batchIDs.has(el.id) || (el.containerId && batchIDs.has(el.containerId))
      )
      // A carried element keeps its own identity and geometry and takes only
      // the binding metadata the conversion computed for it. UNIONED, never
      // assigned: a carried box already carries a boundElements entry for its
      // own text label, and overwriting the list would unbind the label —
      // leaving its caption on the canvas attached to nothing.
      const merged = existing.map((el) => {
        const c = convertedByID.get(el.id)
        if (!c || batchIDs.has(el.id)) return el
        const seen = new Set()
        const bound = [...(el.boundElements || []), ...(c.boundElements || [])].filter((b) => {
          if (!b || seen.has(b.id)) return false
          seen.add(b.id)
          return true
        })
        return { ...el, boundElements: bound, version: (el.version || 1) + 1, versionNonce: nonce() }
      })

      api.updateScene({ elements: [...merged, ...fresh] })
      await saveNow()
      // The ids actually stored, not the ids asked for. If Excalidraw ever
      // stops honouring a supplied id, the answer names what really landed
      // rather than handing back ids that point at nothing. The geometry is
      // read off the same scene for the same reason — see `sceneAnswer`.
      const addedIDs = fresh.filter((el) => !el.containerId).map((el) => el.id)
      return { ok: true, ids: addedIDs, ...sceneAnswer(addedIDs) }
    }

    if (op.kind === 'update') {
      const target = existing.find((el) => el.id === op.id)
      if (!target) return { ok: false, unknown: [op.id] }

      // **A bound arrow's position belongs to its endpoints, so `at` is
      // refused for one.** `edgePoints` decides where it is drawn, and
      // `reflowArrowsTouching` re-runs that for arrows bound TO what moved —
      // never for the moved arrow itself. So `at` used to move the arrow's x/y
      // and nothing else: still bound, so the digest went on reporting
      // `n1 → n2` while the picture drew it somewhere neither box is. Re-running
      // edgePoints instead would put it straight back and answer `ok` for a
      // move that did not happen — the same silent success in a different
      // place. Either binding is enough: a half-bound arrow's bound end is
      // still decided by its box. Refused whole, before anything is written.
      //
      // **The advice differs by how it is bound.** `reflowArrowsTouching`
      // redraws only an arrow bound at BOTH ends to elements still on the
      // board, so "move an endpoint and the arrow follows" is true only for
      // that one. Offered for a half-bound arrow it answers `ok` and leaves the
      // arrow pointing at nothing — the silent success this refusal exists to
      // prevent, reached by following the refusal.
      if (
        target.type === 'arrow' &&
        (op.x !== undefined || op.y !== undefined) &&
        (target.startBinding || target.endBinding)
      ) {
        const onBoard = (binding) =>
          !!binding && existing.some((el) => el.id === binding.elementId && !el.isDeleted)
        const followsItsEnds = onBoard(target.startBinding) && onBoard(target.endBinding)
        return {
          ok: false,
          reason: followsItsEnds
            ? `"${op.id}" is an arrow bound to the elements it connects, so its position is ` +
              'decided by them and `at` cannot move it. Move one of its endpoints instead and ' +
              'the arrow follows, or whiteboard_delete it and whiteboard_add a new arrow with ' +
              'different `from` and `to`.'
            : `"${op.id}" is an arrow bound at one end, so that end's position is decided by the ` +
              'element it is bound to and `at` cannot move it. Moving that element does not move ' +
              'this arrow either; whiteboard_delete it and whiteboard_add a new arrow instead.',
        }
      }

      // Resolved BEFORE anything is written, and a miss refuses the WHOLE op.
      //
      // textTargetFor returns null for any box, ellipse, diamond or arrow the
      // user drew without a label, and this arm used to answer `ok` having
      // changed nothing — the same silent success that `text` on an image had,
      // and which Whiteboard.Write now refuses in Swift. Swift cannot refuse
      // this one: whether an element carries a label is a fact about the live
      // scene, which only this page holds.
      //
      // Refused whole rather than partially applied, the rule the
      // arrow-cannot-bind-to-an-image case already states: an `at` + `text`
      // call that moved the element and silently dropped the words would leave
      // the board in a state the answer does not describe. Nothing below this
      // line runs, so updateScene and saveNow are never reached.
      let textEl = null
      if (op.text !== undefined) {
        textEl = textTargetFor(existing, target)
        if (!textEl) {
          // Names what can actually be done, and deliberately does NOT say
          // "add a label with whiteboard_add": that tool always mints a NEW
          // element and cannot attach words to one already on the board, so
          // advice to reach for it there is advice an agent follows into a
          // second box sitting on top of the first. The two honest paths are
          // both stated instead.
          return {
            ok: false,
            reason:
              `"${op.id}" was drawn without a label, so it carries no words on the ` +
              'canvas and there is nothing for `text` to change. Nothing can attach ' +
              'words to an element that is already on the board. Either draw a ' +
              'replacement — whiteboard_add with `text` and the same `at`, then ' +
              'whiteboard_delete this one — or add a separate text element beside it. ' +
              'read_whiteboard reports the words each element already has.',
          }
        }
      }

      // Per axis, and against the position the element is being moved FROM.
      // updatePlan always sends both, but the page has always guarded them
      // separately and a half-move must shift the label by half.
      const dx = op.x !== undefined ? op.x - (target.x || 0) : 0
      const dy = op.y !== undefined ? op.y - (target.y || 0) : 0
      const label = dx || dy ? boundLabelOf(existing, target) : null

      const next = existing.map((el) => {
        let out = el
        if (label && el.id === label.id) {
          return shiftLabel(el, dx, dy)
        }
        if (el.id === op.id) {
          out = { ...out }
          if (op.x !== undefined) out.x = op.x
          if (op.y !== undefined) out.y = op.y
          if (op.strokeColor !== undefined) out.strokeColor = op.strokeColor
          if (op.backgroundColor !== undefined) out.backgroundColor = op.backgroundColor
          if (op.caption !== undefined && op.captionKey) {
            // SPREAD, never assign. This same dictionary carries atelierKind
            // for a note and atelierAuthor for anything an agent drew, so a
            // fresh object would silently demote a note to a box in the digest
            // and disown an agent's own element — the shape of PR 3's
            // boundElements overwrite, and invisible in exactly the same way.
            const data = { ...(out.customData || {}) }
            // The KEY is not spelled here. customData keys live in exactly one
            // place, Whiteboard.Element, and this page cannot import it — so
            // Swift sends the key with the value rather than both ends carrying
            // a literal that nothing keeps in step. A rename on that side would
            // otherwise leave this writing the old key, and the caption would
            // reach the board while vanishing from the digest.
            //
            // Cleared by REMOVING the key rather than storing "": the digest
            // renders a caption line for any caption it finds, so an empty
            // string would leave a blank one under the image forever.
            if (op.caption === '') delete data[op.captionKey]
            else data[op.captionKey] = op.caption
            out.customData = data
          }
          out.version = (out.version || 1) + 1
          out.versionNonce = nonce()
        }
        return out
      })
      // **Retexting resizes what carries the words**, or auto-sizing is a
      // promise the neighbouring tool quietly breaks. `whiteboard_add` sizes a
      // box to its label; retexting that box used to write the new string onto
      // the label and leave the container at the size the OLD string earned, so
      // a one-word box retexted to a sentence spilled its text outside its own
      // outline — the exact failure auto-sizing exists to fix, reached through
      // the other call. A bare text element had the mirror of it: its own
      // `width` and `height` went stale, which is what `getCommonBounds` reads,
      // so the board's extent was measured against words that are no longer
      // there and the next unplaced element was placed against a lie.
      //
      // Both are fixed the same way, and the way is deliberately not arithmetic
      // of our own: the SAME conversion the add arm runs computes the answer and
      // the result is transplanted. Excalidraw's `redrawTextBoundingBox` is what
      // does this on the add path and it is not exported.
      let resized = false
      if (textEl) {
        // By id, not by the object resolved above: a label that also MOVED has
        // already been replaced in `next`, and writing the pre-move object back
        // would silently undo the shift.
        const i = next.findIndex((el) => el.id === textEl.id)
        // Both fields: `originalText` is the source the editor reopens with,
        // `text` is what is drawn. Setting only one leaves the board showing
        // a different string from the one the digest reports.
        next[i] = {
          ...next[i],
          text: op.text,
          originalText: op.text,
          version: (next[i].version || 1) + 1,
          versionNonce: nonce(),
        }
        // **An arrow is excluded, and it is a real case rather than caution.**
        // An arrow may carry a label — `Write.skeletons` sets one for every kind
        // — so retexting a labelled arrow arrives here with an arrow as the
        // container. Sizing it would be wrong twice over. The skeleton below
        // cannot carry the arrow's own `points`, so the conversion rebuilds it
        // as a straight line from (0,0) to (width, height); and
        // `computeContainerDimensionForBoundText` has a separate `arrow` branch
        // that grows by `padding * 8`. Transplanting that width onto an arrow
        // whose `points` never changed leaves its frame disagreeing with the
        // line that actually renders, and `reflowArrowsTouching` cannot repair
        // it — it writes `x`, `y` and `points`, never `width` or `height`.
        //
        // Excalidraw draws the same line itself: `redrawTextBoundingBox` guards
        // its height growth with `!isArrowElement(container)`. And so does the
        // add arm, where `isBoxy` excludes an arrow from sizing. An arrow's
        // geometry is `edgePoints`' answer at both ends.
        const container = next.find(
          (el) => el.id === op.id && el.id !== textEl.id && el.type !== 'arrow'
        )
        // The container's CURRENT width and height go in, and that is what makes
        // this GROW-ONLY: `redrawTextBoundingBox` mutates a dimension only when
        // the text exceeds it. So a box the user deliberately drew large keeps
        // its size and only one that is too small changes. Nothing here decides
        // a policy; it reproduces Excalidraw's, which is the only way to be sure
        // the outline matches the text that will be drawn inside it.
        //
        // Every font field is carried from the label that is really there rather
        // than defaulted: a user may have drawn this box with any of them, and a
        // measurement taken at the wrong font size is a box that fits a
        // rendering nobody sees.
        const skeleton = container
          ? {
              type: container.type,
              id: container.id,
              x: container.x,
              y: container.y,
              width: container.width,
              height: container.height,
              label: {
                text: op.text,
                fontSize: textEl.fontSize,
                fontFamily: textEl.fontFamily,
                textAlign: textEl.textAlign,
                verticalAlign: textEl.verticalAlign,
              },
            }
          : {
              type: 'text',
              id: textEl.id,
              x: next[i].x,
              y: next[i].y,
              text: op.text,
              fontSize: textEl.fontSize,
              fontFamily: textEl.fontFamily,
            }
        const converted = convertToExcalidrawElements([skeleton], { regenerateIds: false })
        if (container) {
          const grown = converted.find((el) => el.id === container.id)
          // The label's own position is transplanted along with its size.
          // Recomputing it is what `shiftLabel` refuses to do, and for the
          // reason stated there: the inscribed-rect maths is per-shape and not
          // exported. Taking it from a conversion means never spelling it.
          const placed = converted.find((el) => el.containerId === container.id)
          if (grown && placed) {
            const c = next.findIndex((el) => el.id === container.id)
            resized = grown.width !== container.width || grown.height !== container.height
            next[c] = {
              ...next[c],
              width: grown.width,
              height: grown.height,
              version: (next[c].version || 1) + 1,
              versionNonce: nonce(),
            }
            next[i] = {
              ...next[i],
              // `text` as the conversion WRAPPED it, `originalText` as the agent
              // wrote it — the same split the write above makes, and the reason
              // the wrapped form must not become the source: the next edit would
              // reopen with hard line breaks nobody typed.
              text: placed.text,
              originalText: op.text,
              x: placed.x,
              y: placed.y,
              width: placed.width,
              height: placed.height,
            }
          }
        } else {
          const measured = converted.find((el) => el.id === textEl.id)
          if (measured) {
            resized = measured.width !== textEl.width || measured.height !== textEl.height
            next[i] = { ...next[i], width: measured.width, height: measured.height }
          }
        }
      }
      // A move drags every arrow attached to this element with it. The label
      // has already been dragged, above, and does not join this set: the set
      // names ids an arrow may be BOUND to, and nothing binds to a container's
      // own label, so adding it would be a no-op rather than a second reflow.
      //
      // **A RESIZE drags them too**, and that is the half this used to miss
      // because nothing could resize an element here. `edgePoints` joins the
      // FACES of two shapes, so growing a box moves the face its arrow lands on
      // while the arrow stays where it was — still bound, so the digest goes on
      // reporting the connection quite correctly, with the picture showing an
      // arrow that stops short of the box or runs inside it. The same silent
      // shape as moving a bound element, which is why it takes the same answer.
      const moved = op.x !== undefined || op.y !== undefined || resized
      api.updateScene({
        elements: moved ? reflowArrowsTouching(next, new Set([op.id])) : next,
      })
      await saveNow()
      return { ok: true, ids: [op.id], ...sceneAnswer([op.id]) }
    }

    // A captured screen region. Not part of the agent vocabulary — an agent
    // cannot produce image bytes — but it goes through this same function, and
    // therefore the same saveNow(), rather than growing a second write path.
    if (op.kind === 'image') {
      // The file reaches Excalidraw as an ASSET-SCHEME URL, never as bytes —
      // the same rule savedFiles() follows on reload. That is what keeps
      // board.excalidraw free of image data: save()'s saveAsset loop skips
      // anything whose dataURL has no comma in it, so these bytes are never
      // posted back, and serializeAsJSON is handed an empty files map anyway.
      api.addFiles([
        {
          id: op.fileId,
          mimeType: op.mimeType,
          dataURL: window.__whiteboardAssetBase + op.name,
          created: Date.now(),
        },
      ])
      const converted = convertToExcalidrawElements(
        [
          {
            type: 'image',
            id: op.id,
            fileId: op.fileId,
            x: op.x,
            y: op.y,
            width: op.width,
            height: op.height,
          },
        ],
        { regenerateIds: false }
      )
      api.updateScene({ elements: [...existing, ...converted] })
      await saveNow()
      // Deliberately unmarked by atelierAuthor: the user pressed the button, so
      // the digest must not report this as something an agent put there.
      const captured = converted.map((el) => el.id)
      return { ok: true, ids: captured, ...sceneAnswer(captured) }
    }

    // A mermaid definition, expanded by Excalidraw's own converter.
    //
    // This is the one op Swift hands over WITHOUT having validated it: only
    // `parseMermaidToExcalidraw` can say whether a definition parses, and only
    // the page learns how big the result is. It is the same converter, and the
    // same three calls, that Excalidraw runs when mermaid text is pasted onto
    // the canvas — parse, convert with regenerated ids, add the files — so an
    // agent's diagram and a user's paste are the same diagram.
    //
    // The library is a dependency of @excalidraw/excalidraw and already in the
    // bundle for that paste path; the dynamic import shares its chunk rather
    // than adding one. package.json pins the same version explicitly so the
    // import cannot silently break when Excalidraw next changes what it pulls.
    if (op.kind === 'mermaid') {
      const { parseMermaidToExcalidraw } = await import('@excalidraw/mermaid-to-excalidraw')
      // A parse error propagates to the catch below and is refused with
      // mermaid's own message; nothing has touched the scene by then.
      const { elements: skeletons, files: mermaidFiles = {} } = await parseMermaidToExcalidraw(
        op.definition
      )
      if (!skeletons.length) return { ok: false, reason: 'the definition produced no elements' }

      // **A supported type that arrives as one image was degraded, not drawn.**
      // See `expandableMermaidKeywords`: the converter swallows a per-type
      // parser failure and renders the diagram as a flat SVG instead, so the
      // board gets a picture where the tool promised editable boxes. Reported
      // rather than refused — mermaid did render the definition, and throwing
      // the rendering away would leave the caller with nothing at all. An
      // unrecognised keyword says nothing; this note may only ever be added.
      const keyword = mermaidKeyword(op.definition)
      const note =
        skeletons.length === 1 &&
        skeletons[0].type === 'image' &&
        keyword &&
        expandableMermaidKeywords.has(keyword)
          ? `mermaid could not expand this ${keyword} diagram into editable elements and ` +
            'rendered it as a single image instead. The board carries a picture of the ' +
            'diagram, not boxes and arrows. This usually means the definition uses syntax ' +
            "the converter does not handle; the image's caption holds the definition."
          : null
      if (note) console.error('whiteboard:', note)

      // **Not every skeleton the converter emits carries coordinates.** A
      // class diagram with a `namespace` block emits one
      // `{type, id, name, children}` frame per namespace, with no x and no y
      // (measured: `mermaid-to-excalidraw` 2.2.2, converter/types/class.js) —
      // Excalidraw derives a frame's bounds from the children it names. Read
      // through `el.x || 0` such a skeleton clamped `minX` and `minY` to zero,
      // so `dx`/`dy` were computed against an origin no element is at and the
      // whole diagram landed offset from the `at` the tool promises to place
      // its top-left corner on. Translating one is equally meaningless: it
      // would stamp a bare `dx`/`dy` onto a shape whose geometry comes from
      // elsewhere.
      const isPlaceable = (el) => typeof el.x === 'number' && typeof el.y === 'number'
      const placeable = skeletons.filter(isPlaceable)
      // Placed by translating the whole diagram so its top-left lands where
      // Swift said. The converter lays out from its own origin, and a diagram
      // left there lands on top of whatever the user has near (0,0) — which
      // reads perfectly well in the digest, since the coordinates are real.
      //
      // A diagram of nothing but frames cannot happen — a namespace frame
      // names the classes it contains — but a zero-length `Math.min` answers
      // `Infinity`, so the guard is written rather than argued.
      const minX = placeable.length ? Math.min(...placeable.map((el) => el.x)) : 0
      const minY = placeable.length ? Math.min(...placeable.map((el) => el.y)) : 0
      const dx = op.x - minX
      const dy = op.y - minY
      const placed = skeletons.map((el) => {
        // SPREAD customData, never assign — the rule the update arm states.
        // Nothing the converter emits carries any today, but the marker Swift
        // sends must not be what erases a future key.
        const data = { ...(el.customData || {}), ...(op.customData || {}) }
        // A diagram type the converter cannot express arrives as one image.
        // It carries no words on the canvas, so the definition is its caption;
        // the key travels with the op because this page cannot spell it.
        if (el.type === 'image' && op.captionKey) data[op.captionKey] = op.definition
        if (!isPlaceable(el)) return { ...el, customData: data }
        return { ...el, x: el.x + dx, y: el.y + dy, customData: data }
      })

      // Regenerated ids, deliberately — the opposite of the add arm. Mermaid
      // names its nodes `A`, `B`, and a second diagram keeping those ids would
      // collide with the first; the converter remaps bindings and container
      // ids along with them. That is also why Swift minted nothing: the ids
      // an agent gets back are whatever really landed, read off `converted`.
      const converted = convertToExcalidrawElements(placed, { regenerateIds: true })
      const fileList = Object.values(mermaidFiles)
      // Before the scene, so the image has bytes to draw the moment it lands.
      // Each file's dataURL is a real `data:` URL, so save()'s loop posts it to
      // assets/ the way a pasted image's bytes are posted.
      //
      // **These fileIds are the converter's nanoids, NOT a SHA-1 of the bytes,
      // and that is a documented exception rather than an oversight.** The
      // capture button names its file by the lowercase hex SHA-1 of its bytes
      // because that is Excalidraw's own convention — but Excalidraw's own
      // `generateIdFromFile` says of itself "generates SHA-1 digest from
      // supplied file (if not supported, falls back to a 40-char base64 random
      // id)", so even a pasted image is not guaranteed to be content-named.
      // The invariant that actually matters is unchanged and is about the
      // JOIN, not the hash: the stem of a file in assets/ IS the fileId on its
      // image element, and a nanoid satisfies that as well as a digest does.
      //
      // What is lost is only deduplication — the same diagram added twice
      // writes two identical SVGs into assets/. Hashing here would mean
      // `crypto.subtle` in a custom-scheme page that may not be a secure
      // context, with a silent random-id fallback when it is not: two naming
      // rules where there is currently one join, to save a few kilobytes.
      if (fileList.length) api.addFiles(fileList)
      // **Re-read, because this arm is the only one that awaits.** Every other
      // op is synchronous between the `existing` snapshot at the top of this
      // function and its `updateScene`, so nothing can land in between. This
      // one awaits a dynamic import and then `parseMermaidToExcalidraw`, which
      // does real DOM layout and takes hundreds of milliseconds to seconds — a
      // user stroke, a drag, a capture or another agent's write landing in that
      // window would be replaced wholesale by the stale snapshot, and
      // `saveNow()` below persists the loss after the caller has already been
      // answered `ok`. The snapshot above is still right for everything before
      // the await; this is the one read that has to be taken at write time.
      api.updateScene({ elements: [...api.getSceneElements(), ...converted] })
      await saveNow()
      // A frame is left out for the same reason a bound label is: it is not an
      // element of the vocabulary this tool answers in. A namespace frame is a
      // grouping Excalidraw derives from the classes it contains, and handing
      // its id back invites an agent to move or delete it as though it were a
      // box. Filtered on the converted type rather than on which skeleton it
      // came from, because `regenerateIds: true` has already remapped the ids.
      const diagramIDs = converted
        .filter((el) => !el.containerId && el.type !== 'frame')
        .map((el) => el.id)
      return {
        ok: true,
        ids: diagramIDs,
        // How big the diagram came out is the one thing a caller could not know
        // without a second `read_whiteboard`, because only the converter
        // decides it. Answering it here is what retires that round trip.
        ...sceneAnswer(diagramIDs),
        // Present only when the diagram was degraded to an image. `Host.apply`
        // logs it; putting it in front of the agent is one line in
        // `WorkspaceActions.whiteboardAdd`, which is not this file's to write.
        ...(note ? { note } : {}),
      }
    }

    if (op.kind === 'delete') {
      const present = new Set(existing.map((el) => el.id))
      // An id that is already gone is SUCCESS, not a refusal — that is what
      // makes whiteboard_delete safe to replay after a lost connection.
      const removed = op.ids.filter((id) => present.has(id))
      const doomed = new Set(removed)
      // A container's bound label is a separate element; leaving it behind
      // would strand a text element with a containerId pointing at nothing.
      for (const el of existing) {
        if (el.containerId && doomed.has(el.containerId)) doomed.add(el.id)
      }
      if (removed.length) {
        const survivors = existing.filter((el) => !doomed.has(el.id))
        api.updateScene({ elements: unbindFrom(survivors, doomed) })
        await saveNow()
      }
      // No rects — these elements are gone, and a rectangle for one would be a
      // geometry the board does not have. The board's own extent still travels,
      // because a delete is one of the two things that SHRINKS it.
      return { ok: true, ids: removed, ...sceneAnswer([]) }
    }

    return { ok: false, reason: `unknown operation ${op.kind}` }
  } catch (e) {
    console.error('whiteboard: apply failed', e)
    return { ok: false, reason: String(e) }
  }
}
