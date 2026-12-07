import bindings from "@dotfiles/tiling/bindings" with { type: "json" };
import type { NonEmptyArray } from "effect/Array";
import presets from "../../presets.json" with { type: "json" };

const CYCLE_RESET_AFTER_MS = 900;
const singleCell = [1, 1] as const;

export type Rect = {
  x: number;
  y: number;
  width: number;
  height: number;
};

export type Size = {
  width: number;
  height: number;
};

export type BindingName = keyof typeof bindings;

export type Binding = {
  kde: { title: string; accelerator: string };
  gnome: { summary: string; accelerator: string };
} & (
  | { action: "cycle"; presets: NonEmptyArray<LayoutPreset> }
  | { action: "maximize"; presets: [] }
);

// Both bundle builds validate this JSON contract with Effect Schema
export const BINDINGS = bindings as Record<BindingName, Binding>;
export const BINDING_NAMES = Object.keys(BINDINGS) as BindingName[];

export type CycleState = {
  bindingName: BindingName | null;
  step: number;
  lastUsed: number;
};

type Anchor = "start" | "center" | "end";
type Layout = { anchor: readonly [horizontal: Anchor, vertical: Anchor] } & (
  | { kind: "center" }
  | { kind: "inset"; basisPoints: number }
  | {
      kind: "grid";
      grid: readonly [columns: number, rows: number];
      cell: readonly [column: number, row: number];
      span?: readonly [columns: number, rows: number];
    }
);

export type LayoutPreset = keyof typeof presets;
// Both bundle builds validate the geometry before emitting platform code
const LAYOUT_PRESETS = presets as unknown as Record<LayoutPreset, Layout>;

export const LAYOUT_PRESET_NAMES = Object.keys(LAYOUT_PRESETS) as LayoutPreset[];

export function createCycleState(): CycleState {
  return {
    bindingName: null,
    step: 0,
    lastUsed: 0,
  };
}

export function advanceCycle(
  cycle: CycleState,
  bindingName: BindingName,
  length: number,
  now: number,
) {
  if (
    cycle.bindingName === bindingName &&
    now - cycle.lastUsed <= CYCLE_RESET_AFTER_MS
  ) {
    cycle.step = (cycle.step + 1) % length;
    cycle.lastUsed = now;
    return cycle.step;
  }

  cycle.bindingName = bindingName;
  cycle.step = 0;
  cycle.lastUsed = now;
  return cycle.step;
}

export function resolveLayoutPresetRect(
  workArea: Rect,
  current: Rect,
  preset: LayoutPreset,
): Rect {
  const layout = LAYOUT_PRESETS[preset];
  switch (layout.kind) {
    case "center":
      return centerCurrentWindow(workArea, current);
    case "inset":
      return insetRect(workArea, layout.basisPoints);
    case "grid":
      return gridRect(workArea, layout);
  }
}

export function fitLayoutPresetRectToMinimumSize(
  workArea: Rect,
  rect: Rect,
  preset: LayoutPreset,
  minimum: Size,
): Rect {
  const width = Math.min(Math.max(rect.width, minimum.width), workArea.width);
  const height = Math.min(Math.max(rect.height, minimum.height), workArea.height);
  const [horizontal, vertical] = LAYOUT_PRESETS[preset].anchor;

  return roundedWithin(workArea, {
    x: anchoredPosition(rect.x, rect.width, width, horizontal),
    y: anchoredPosition(rect.y, rect.height, height, vertical),
    width,
    height,
  });
}

function anchoredPosition(
  rectStart: number,
  rectSize: number,
  nextSize: number,
  anchor: Anchor,
) {
  switch (anchor) {
    case "center":
      return rectStart + (rectSize - nextSize) / 2;
    case "end":
      return rectStart + rectSize - nextSize;
    default:
      return rectStart;
  }
}

function roundedWithin(workArea: Rect, rect: Rect): Rect {
  const width = Math.min(Math.max(Math.round(rect.width), 1), workArea.width);
  const height = Math.min(Math.max(Math.round(rect.height), 1), workArea.height);
  const maxX = workArea.x + workArea.width - width;
  const maxY = workArea.y + workArea.height - height;

  return {
    x: Math.min(Math.max(Math.round(rect.x), workArea.x), maxX),
    y: Math.min(Math.max(Math.round(rect.y), workArea.y), maxY),
    width,
    height,
  };
}

function centerCurrentWindow(workArea: Rect, current: Rect): Rect {
  const width = Math.min(current.width, workArea.width);
  const height = Math.min(current.height, workArea.height);

  return roundedWithin(workArea, {
    x: workArea.x + (workArea.width - width) / 2,
    y: workArea.y + (workArea.height - height) / 2,
    width,
    height,
  });
}

function insetRect(workArea: Rect, inset: number): Rect {
  const basisPoints = 10_000;
  const remaining = basisPoints - 2 * inset;
  return roundedWithin(workArea, {
    x: workArea.x + (workArea.width * inset) / basisPoints,
    y: workArea.y + (workArea.height * inset) / basisPoints,
    width: (workArea.width * remaining) / basisPoints,
    height: (workArea.height * remaining) / basisPoints,
  });
}

function gridRect(
  workArea: Rect,
  {
    grid: [columns, rows],
    cell: [column, row],
    span: [width, height] = singleCell,
  }: Extract<Layout, { kind: "grid" }>,
): Rect {
  return roundedWithin(workArea, {
    x: workArea.x + (workArea.width * column) / columns,
    y: workArea.y + (workArea.height * row) / rows,
    width: (workArea.width * width) / columns,
    height: (workArea.height * height) / rows,
  });
}
