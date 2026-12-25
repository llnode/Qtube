import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BigScreenOverride,
  BrowseOrientationKind,
  DisplayPolicyDecision,
  DisplaySnapshotInfo,
  evaluateDisplayPolicy,
  FullscreenOrientationKind,
  hasActiveMirrorOrExternalDisplay,
  isProjectedDisplayName,
  resolveFullscreenOrientation
} from './DisplayLayoutPolicy';

const TAG = 'WindowDisplayAdapter';
const SCREEN_CAPTURE_BUNDLES: string[] = [
  'com.huawei.hmos.screenrecorder',
  'com.ohos.screenrecorder',
  'com.huawei.hmos.screenshot'
];

function isScreenRecorderCapturing(): boolean {
  try {
    return display.isCaptured(SCREEN_CAPTURE_BUNDLES) === true;
  } catch (_) {
    try {
      return display.isCaptured() === true;
    } catch (_inner) {
      return false;
    }
  }
}

function toWindowOrientation(kind: BrowseOrientationKind): window.Orientation {
  if (kind === 'landscape') {
    return window.Orientation.LANDSCAPE;
  }
  if (kind === 'auto_rotation_landscape') {
    return window.Orientation.AUTO_ROTATION_LANDSCAPE;
  }
  if (kind === 'follow_desktop') {
    return window.Orientation.FOLLOW_DESKTOP;
  }
  if (kind === 'auto_rotation_unspecified') {
    return window.Orientation.AUTO_ROTATION_UNSPECIFIED;
  }
  if (kind === 'auto_rotation_restricted') {
    return window.Orientation.AUTO_ROTATION_RESTRICTED;
  }
  return window.Orientation.FOLLOW_DESKTOP;
}

function toDisplaySnapshot(item: display.Display): DisplaySnapshotInfo {
  const mode = item.sourceMode;
  return {
    id: item.id,
    name: typeof item.name === 'string' ? item.name : undefined,
    width: item.width,
    height: item.height,
    state: item.state,
    sourceMode: typeof mode === 'number' ? mode : undefined
  };
}

export class WindowDisplayAdapter {
  private static mainWindow?: window.Window;
  private static attached: boolean = false;
  private static currentDecision: DisplayPolicyDecision = evaluateDisplayPolicy({
    deviceType: deviceInfo.deviceType,
    displayWidthVp: 0,
    displayHeightVp: 0,
    windowWidthVp: 0,
    windowHeightVp: 0,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  private static landscapeMultiWindowEnabled?: boolean;
  private static lastBrowseOrientation?: window.Orientation;
  private static lastOrientationDisplayId: number = -1;
  private static manualOverride: BigScreenOverride = 'auto';
  private static lastExternalOrMirrorActive: boolean = false;
  private static lastExternalDisplayActive: boolean = false;
  private static foldableExpanded: boolean = false;
  private static foldListenerAttached: boolean = false;
  private static lastWindowWidthVp: number = 0;
  private static lastWindowHeightVp: number = 0;
  private static lastTopologyLog: string = '';
  private static autoMaximizedDisplayIds: Set<number> = new Set();
  private static cacheBustedDisplayIds: Set<number> = new Set();
  private static retryTimer: number = -1;
  private static refreshChain: Promise<void> = Promise.resolve();
  private static continuePositionOwner: string = '';
  private static continuePositionReader?: () => number;

  static setContinuePositionReader(owner: string, reader?: () => number): void {
    if (reader) {
      WindowDisplayAdapter.continuePositionOwner = owner;
      WindowDisplayAdapter.continuePositionReader = reader;
    } else if (WindowDisplayAdapter.continuePositionOwner === owner) {
      WindowDisplayAdapter.continuePositionOwner = '';
      WindowDisplayAdapter.continuePositionReader = undefined;
    }
  }

  static readLiveContinuePosition(): number | undefined {
    const reader = WindowDisplayAdapter.continuePositionReader;
    if (!reader) {
      return undefined;
    }
    try {
      const value = reader();
      return Number.isFinite(value) && value >= 0 ? value : undefined;
    } catch (_) {
      return undefined;
    }
  }

  static runWindowTransition(task: () => Promise<void>): void {
    WindowDisplayAdapter.refreshChain = WindowDisplayAdapter.refreshChain
      .then(() => task())
      .catch(() => {});
  }

  static isExternalProjectedDisplay(): boolean {
    return WindowDisplayAdapter.lastExternalDisplayActive;
  }

  private static readFoldableExpanded(): boolean {
    try {
      if (!display.isFoldable()) {
        return false;
      }
      const foldStatus = display.getFoldStatus();
      return foldStatus === display.FoldStatus.FOLD_STATUS_EXPANDED ||
        foldStatus === display.FoldStatus.FOLD_STATUS_HALF_FOLDED;
    } catch (_) {
      return false;
    }
  }

  private static readonly onFoldStatusChanged = (_status: display.FoldStatus): void => {
    WindowDisplayAdapter.foldableExpanded = WindowDisplayAdapter.readFoldableExpanded();
    WindowDisplayAdapter.scheduleRefresh(false);
  };

  static resolveFullscreenOrientation(isShortsPortrait: boolean): FullscreenOrientationKind {
    return resolveFullscreenOrientation({
      deviceType: deviceInfo.deviceType,
      isExternalDisplay: WindowDisplayAdapter.lastExternalDisplayActive,
      isFoldableExpanded: WindowDisplayAdapter.foldableExpanded || WindowDisplayAdapter.readFoldableExpanded(),
      windowWidthVp: WindowDisplayAdapter.lastWindowWidthVp,
      windowHeightVp: WindowDisplayAdapter.lastWindowHeightVp,
      isShortsPortrait,
      manualOverride: WindowDisplayAdapter.manualOverride
    });
  }

  private static clearRetryTimer(): void {
    if (WindowDisplayAdapter.retryTimer >= 0) {
      clearTimeout(WindowDisplayAdapter.retryTimer);
      WindowDisplayAdapter.retryTimer = -1;
    }
  }

  private static scheduleExternalRetry(): void {
    WindowDisplayAdapter.clearRetryTimer();
    WindowDisplayAdapter.retryTimer = setTimeout(() => {
      WindowDisplayAdapter.retryTimer = -1;
      WindowDisplayAdapter.scheduleRefresh(true);
    }, 350);
  }

  private static readonly onDisplayIdChanged = (displayId: number): void => {
    WindowDisplayAdapter.lastOrientationDisplayId = -1;
    WindowDisplayAdapter.cacheBustedDisplayIds.clear();
    // Prune other display IDs so re-entering SuperDesktop later can auto-maximize again.
    for (const id of Array.from(WindowDisplayAdapter.autoMaximizedDisplayIds)) {
      if (id !== displayId) {
        WindowDisplayAdapter.autoMaximizedDisplayIds.delete(id);
      }
    }
    WindowDisplayAdapter.scheduleRefresh(true);
    WindowDisplayAdapter.scheduleExternalRetry();
  };

  private static readonly onSystemDisplayChanged = (_displayId: number): void => {
    WindowDisplayAdapter.scheduleRefresh(true);
  };

  private static readonly onSystemDisplayRemoved = (displayId: number): void => {
    WindowDisplayAdapter.autoMaximizedDisplayIds.delete(displayId);
    WindowDisplayAdapter.cacheBustedDisplayIds.delete(displayId);
    WindowDisplayAdapter.scheduleRefresh(true);
  };

  private static readonly onWindowSizeChanged = (_size: window.Size): void => {
    WindowDisplayAdapter.scheduleRefresh(false);
  };

  private static readonly onWindowStatusChanged = (status: window.WindowStatusType): void => {
    AppStorage.setOrCreate('qtubeWindowStatus', status);
    WindowDisplayAdapter.scheduleRefresh(status === window.WindowStatusType.FLOATING);
  };

  private static readonly onAvoidAreaChanged = (options: window.AvoidAreaOptions): void => {
    if (options.type !== window.AvoidAreaType.TYPE_SYSTEM &&
      options.type !== window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      return;
    }
    const rev = (AppStorage.get<number>('qtubeAvoidRevision') ?? 0) + 1;
    AppStorage.setOrCreate('qtubeAvoidRevision', rev);
  };

  static async attach(mainWindow: window.Window): Promise<void> {
    if (WindowDisplayAdapter.attached && WindowDisplayAdapter.mainWindow === mainWindow) {
      const pending = WindowDisplayAdapter.refreshChain
        .then(() => WindowDisplayAdapter.refresh(true))
        .catch(() => {});
      WindowDisplayAdapter.refreshChain = pending;
      await pending;
      return;
    }
    if (WindowDisplayAdapter.attached) {
      WindowDisplayAdapter.detach(false);
    }
    WindowDisplayAdapter.mainWindow = mainWindow;
    WindowDisplayAdapter.attached = true;
    WindowDisplayAdapter.landscapeMultiWindowEnabled = undefined;
    WindowDisplayAdapter.lastBrowseOrientation = undefined;
    WindowDisplayAdapter.lastOrientationDisplayId = -1;

    try {
      mainWindow.on('displayIdChange', WindowDisplayAdapter.onDisplayIdChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'displayIdChange listener unavailable');
    }
    try {
      mainWindow.on('windowSizeChange', WindowDisplayAdapter.onWindowSizeChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'windowSizeChange listener unavailable');
    }
    try {
      mainWindow.on('windowStatusChange', WindowDisplayAdapter.onWindowStatusChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'windowStatusChange listener unavailable');
    }
    try {
      mainWindow.on('avoidAreaChange', WindowDisplayAdapter.onAvoidAreaChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'avoidAreaChange listener unavailable');
    }
    try {
      display.on('add', WindowDisplayAdapter.onSystemDisplayChanged);
      display.on('remove', WindowDisplayAdapter.onSystemDisplayRemoved);
      display.on('change', WindowDisplayAdapter.onSystemDisplayChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'system display listener unavailable');
    }
    try {
      if (display.isFoldable()) {
        WindowDisplayAdapter.foldableExpanded = WindowDisplayAdapter.readFoldableExpanded();
        display.on('foldStatusChange', WindowDisplayAdapter.onFoldStatusChanged);
        WindowDisplayAdapter.foldListenerAttached = true;
      }
    } catch (_) {
      WindowDisplayAdapter.foldableExpanded = false;
      WindowDisplayAdapter.foldListenerAttached = false;
    }

    const initial = WindowDisplayAdapter.refreshChain
      .then(() => WindowDisplayAdapter.refresh(true))
      .catch(() => {});
    WindowDisplayAdapter.refreshChain = initial;
    await initial;
  }

  static detach(clearContinueReader: boolean = true): void {
    const win = WindowDisplayAdapter.mainWindow;
    if (win && WindowDisplayAdapter.attached) {
      try { win.off('displayIdChange', WindowDisplayAdapter.onDisplayIdChanged); } catch (_) {}
      try { win.off('windowSizeChange', WindowDisplayAdapter.onWindowSizeChanged); } catch (_) {}
      try { win.off('windowStatusChange', WindowDisplayAdapter.onWindowStatusChanged); } catch (_) {}
      try { win.off('avoidAreaChange', WindowDisplayAdapter.onAvoidAreaChanged); } catch (_) {}
    }
    if (WindowDisplayAdapter.attached) {
      try { display.off('add', WindowDisplayAdapter.onSystemDisplayChanged); } catch (_) {}
      try { display.off('remove', WindowDisplayAdapter.onSystemDisplayRemoved); } catch (_) {}
      try { display.off('change', WindowDisplayAdapter.onSystemDisplayChanged); } catch (_) {}
      if (WindowDisplayAdapter.foldListenerAttached) {
        try { display.off('foldStatusChange', WindowDisplayAdapter.onFoldStatusChanged); } catch (_) {}
        WindowDisplayAdapter.foldListenerAttached = false;
      }
    }
    WindowDisplayAdapter.clearRetryTimer();
    WindowDisplayAdapter.mainWindow = undefined;
    WindowDisplayAdapter.attached = false;
    WindowDisplayAdapter.landscapeMultiWindowEnabled = undefined;
    WindowDisplayAdapter.lastBrowseOrientation = undefined;
    WindowDisplayAdapter.lastOrientationDisplayId = -1;
    WindowDisplayAdapter.manualOverride = 'auto';
    WindowDisplayAdapter.lastExternalOrMirrorActive = false;
    WindowDisplayAdapter.lastExternalDisplayActive = false;
    WindowDisplayAdapter.foldableExpanded = false;
    WindowDisplayAdapter.lastWindowWidthVp = 0;
    WindowDisplayAdapter.lastWindowHeightVp = 0;
    WindowDisplayAdapter.lastTopologyLog = '';
    WindowDisplayAdapter.autoMaximizedDisplayIds.clear();
    WindowDisplayAdapter.cacheBustedDisplayIds.clear();
    if (clearContinueReader) {
      WindowDisplayAdapter.continuePositionOwner = '';
      WindowDisplayAdapter.continuePositionReader = undefined;
    }
  }

  static syncAppliedOrientation(orientation: window.Orientation): void {
    WindowDisplayAdapter.lastBrowseOrientation =
      orientation === window.Orientation.FOLLOW_DESKTOP ? undefined : orientation;
  }

  static toggleBigScreenLandscape(): void {
    if (WindowDisplayAdapter.currentDecision.forcedLandscapeActive) {
      WindowDisplayAdapter.manualOverride = WindowDisplayAdapter.lastExternalOrMirrorActive ? 'portrait' : 'auto';
    } else {
      WindowDisplayAdapter.manualOverride = 'landscape';
    }
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  static isBigScreenLandscapeActive(): boolean {
    return WindowDisplayAdapter.currentDecision.forcedLandscapeActive;
  }

  static preferredBrowseOrientation(): window.Orientation {
    if (WindowDisplayAdapter.currentDecision.browseOrientation === 'unchanged') {
      return window.Orientation.FOLLOW_DESKTOP;
    }
    return toWindowOrientation(WindowDisplayAdapter.currentDecision.browseOrientation);
  }

  static isBigLandscapeDisplay(): boolean {
    return WindowDisplayAdapter.currentDecision.bigLandscapeDisplay;
  }

  static scheduleRefresh(allowAutoMaximize: boolean = false): void {
    WindowDisplayAdapter.refreshChain = WindowDisplayAdapter.refreshChain
      .then(() => WindowDisplayAdapter.refresh(allowAutoMaximize))
      .catch(() => {});
  }

  static async refresh(allowAutoMaximize: boolean = false): Promise<void> {
    const win = WindowDisplayAdapter.mainWindow;
    if (!WindowDisplayAdapter.attached || !win) {
      return;
    }

    let props: window.WindowProperties | undefined = undefined;
    try {
      props = win.getWindowProperties();
    } catch (_) {
      return;
    }

    let defaultDisplay: display.Display | undefined = undefined;
    try {
      defaultDisplay = display.getDefaultDisplaySync();
    } catch (_) {
      defaultDisplay = undefined;
    }

    const defaultDisplayId = defaultDisplay ? defaultDisplay.id : 0;
    const activeDisplayId = typeof props.displayId === 'number' ?
      props.displayId : defaultDisplayId;
    let activeDisplay: display.Display | undefined = defaultDisplay;
    if (typeof props.displayId === 'number' && (!defaultDisplay || props.displayId !== defaultDisplay.id)) {
      try {
        activeDisplay = display.getDisplayByIdSync(props.displayId);
      } catch (_) {
        activeDisplay = defaultDisplay;
      }
    }

    let allSnapshots: DisplaySnapshotInfo[] = [];
    try {
      const allDisplays = await display.getAllDisplays();
      allSnapshots = allDisplays.map(item => toDisplaySnapshot(item));
    } catch (_) {
      if (defaultDisplay) {
        allSnapshots = [toDisplaySnapshot(defaultDisplay)];
      }
    }
    if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
      return;
    }

    const screenRecording = isScreenRecorderCapturing();
    const activeDisplayName = activeDisplay?.name ?? '';
    const activeSnapshot = allSnapshots.find(d => d.id === activeDisplayId);
    const activeSourceMode = activeSnapshot?.sourceMode ??
      (typeof activeDisplay?.sourceMode === 'number' ? activeDisplay.sourceMode : undefined);
    // Avoid falsely treating the built-in primary display (id=0, which HarmonyOS flips to sourceMode=2 during
    // system screen recording) or a built-in foldable secondary display as an external projected monitor,
    // while preserving SuperLauncher (id=1009, sm=4, name=SuperLauncher) and wireless/wired external displays.
    const isBuiltInPrimary = activeDisplayId === 0 && !isProjectedDisplayName(activeDisplayName);
    const isBuiltInSecondary = activeDisplayId > 0 && activeDisplayId < 100 &&
      !isProjectedDisplayName(activeDisplayName) &&
      (activeSourceMode === 1 ||
        ((activeSourceMode === undefined || activeSourceMode === 0) &&
          (activeDisplayName === '' || /builtin|inner|outer|sub|fold|main|cover|unknown/i.test(activeDisplayName))));
    const isExternalDisplay = isProjectedDisplayName(activeDisplayName) ||
      (!isBuiltInPrimary && !isBuiltInSecondary && (
        activeSourceMode === 2 || activeSourceMode === 3 || activeSourceMode === 4 ||
        activeDisplayId !== 0 ||
        (defaultDisplay !== undefined && activeDisplayId !== defaultDisplay.id)
      ));
    const hasMirrorOrExternal = hasActiveMirrorOrExternalDisplay(allSnapshots, defaultDisplayId, screenRecording);
    const externalOrMirrorNow = isExternalDisplay || hasMirrorOrExternal;
    if (WindowDisplayAdapter.lastExternalOrMirrorActive && !externalOrMirrorNow &&
      WindowDisplayAdapter.manualOverride === 'portrait') {
      WindowDisplayAdapter.manualOverride = 'auto';
    }
    WindowDisplayAdapter.lastExternalOrMirrorActive = externalOrMirrorNow;
    WindowDisplayAdapter.lastExternalDisplayActive = isExternalDisplay;

    const density = activeDisplay && activeDisplay.densityPixels > 0 ? activeDisplay.densityPixels : 3;
    const displayWidthVp = activeDisplay ? activeDisplay.width / density : 0;
    const displayHeightVp = activeDisplay ? activeDisplay.height / density : 0;
    const windowWidthVp = props.windowRect.width > 0 ? props.windowRect.width / density : 0;
    const windowHeightVp = props.windowRect.height > 0 ? props.windowRect.height / density : 0;
    WindowDisplayAdapter.lastWindowWidthVp = windowWidthVp;
    WindowDisplayAdapter.lastWindowHeightVp = windowHeightVp;
    WindowDisplayAdapter.foldableExpanded = WindowDisplayAdapter.readFoldableExpanded();

    let windowStatus = window.WindowStatusType.UNDEFINED;
    try {
      windowStatus = win.getWindowStatus();
    } catch (_) {
      windowStatus = window.WindowStatusType.UNDEFINED;
    }

    const decision = evaluateDisplayPolicy({
      deviceType: deviceInfo.deviceType,
      displayWidthVp,
      displayHeightVp,
      windowWidthVp,
      windowHeightVp,
      isExternalDisplay,
      isFloatingWindow: windowStatus === window.WindowStatusType.FLOATING,
      hasMirrorOrExternalDisplay: hasMirrorOrExternal,
      manualOverride: WindowDisplayAdapter.manualOverride
    });

    const topologySummary = allSnapshots
      .map(d => `${d.id}(${d.name ?? ''}):${d.width}x${d.height}:st=${d.state}:sm=${d.sourceMode ?? -1}`)
      .join(',') +
      `|act=${activeDisplayId}(${activeDisplayName})|win=${Math.round(windowWidthVp)}x${Math.round(windowHeightVp)}` +
      `|ext=${isExternalDisplay}|mir=${hasMirrorOrExternal}|ovr=${WindowDisplayAdapter.manualOverride}|ori=${decision.browseOrientation}`;
    if (topologySummary !== WindowDisplayAdapter.lastTopologyLog) {
      WindowDisplayAdapter.lastTopologyLog = topologySummary;
      hilog.info(0x0, TAG, 'DisplayTopology %{public}s', topologySummary);
    }

    WindowDisplayAdapter.currentDecision = decision;
    AppStorage.setOrCreate('qtubeDisplayId', activeDisplayId);
    AppStorage.setOrCreate('qtubeDisplayWide', decision.bigLandscapeDisplay);
    AppStorage.setOrCreate('qtubeBigScreenLandscape', decision.forcedLandscapeActive);
    AppStorage.setOrCreate('qtubeExternalCastDetected', externalOrMirrorNow);
    AppStorage.setOrCreate('qtubeWindowStatus', windowStatus);

    if (deviceInfo.deviceType === 'tv') {
      return;
    }

    // 1. Toggle landscape multi-window mode (requires preferMultiWindowOrientation: "landscape_auto" in module.json5).
    if (WindowDisplayAdapter.landscapeMultiWindowEnabled !== decision.enableLandscapeMultiWindow) {
      try {
        if (decision.enableLandscapeMultiWindow) {
          await win.enableLandscapeMultiWindow();
        } else {
          await win.disableLandscapeMultiWindow();
        }
        if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
          return;
        }
        WindowDisplayAdapter.landscapeMultiWindowEnabled = decision.enableLandscapeMultiWindow;
      } catch (_) {
        // Not all devices/window states support toggling landscape multi-window.
      }
    }
    if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
      return;
    }

    // 2. Apply browse orientation unless Watch fullscreen is explicitly locking video orientation.
    //    If Watch IS fullscreen and reparented onto an external projected display while stuck portrait,
    //    nudge explicit LANDSCAPE once per display entry so SuperLauncher resizes the virtual screen.
    const watchFullscreen = AppStorage.get<boolean>('qtubeWatchFullscreen') === true;
    const stillPortraitFull = (windowStatus === window.WindowStatusType.FULL_SCREEN ||
      windowStatus === window.WindowStatusType.UNDEFINED) &&
      windowWidthVp > 0 && windowHeightVp > windowWidthVp;
    if (watchFullscreen) {
      if (isExternalDisplay && stillPortraitFull &&
        !WindowDisplayAdapter.cacheBustedDisplayIds.has(activeDisplayId)) {
        WindowDisplayAdapter.cacheBustedDisplayIds.add(activeDisplayId);
        try {
          await win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE);
          if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
            return;
          }
          await win.setPreferredOrientation(window.Orientation.LANDSCAPE);
        } catch (_) {
          // Best-effort reparenting nudge for fullscreen external projection.
        }
      }
    } else {
      if (decision.browseOrientation !== 'unchanged') {
        const targetOrientation = toWindowOrientation(decision.browseOrientation);
        const stillPortraitWhenLandscapeWanted = decision.forcedLandscapeActive && stillPortraitFull;
        const displaySwitched = WindowDisplayAdapter.lastOrientationDisplayId !== activeDisplayId;
        if (WindowDisplayAdapter.lastBrowseOrientation !== targetOrientation ||
          displaySwitched ||
          stillPortraitWhenLandscapeWanted) {
          try {
            let currentPreferred = -1;
            try {
              currentPreferred = win.getPreferredOrientation();
            } catch (_) {
              currentPreferred = -1;
            }
            // If SuperLauncher reparenting left the window portrait while WindowSceneSessionImpl still caches
            // targetOrientation (printing "policy has taken effect" and dropping the IPC), nudge through an
            // alternate landscape enum once per display entry to force a fresh WMS orientation transition.
            if (isExternalDisplay && stillPortraitWhenLandscapeWanted && !displaySwitched &&
              currentPreferred === targetOrientation &&
              !WindowDisplayAdapter.cacheBustedDisplayIds.has(activeDisplayId)) {
              WindowDisplayAdapter.cacheBustedDisplayIds.add(activeDisplayId);
              const bounce = targetOrientation === window.Orientation.LANDSCAPE ?
                window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.LANDSCAPE;
              await win.setPreferredOrientation(bounce);
              if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
                return;
              }
            }
            await win.setPreferredOrientation(targetOrientation);
            if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
              return;
            }
            let afterPreferred = -1;
            try {
              afterPreferred = win.getPreferredOrientation();
            } catch (_) {
              afterPreferred = -1;
            }
            hilog.info(0x0, TAG,
              'Applied orientation target=%{public}d before=%{public}d after=%{public}d display=%{public}d win=%{public}dx%{public}d',
              targetOrientation, currentPreferred, afterPreferred, activeDisplayId,
              Math.round(windowWidthVp), Math.round(windowHeightVp));
            WindowDisplayAdapter.lastBrowseOrientation = targetOrientation;
            WindowDisplayAdapter.lastOrientationDisplayId = activeDisplayId;
            if (displaySwitched && isExternalDisplay && stillPortraitWhenLandscapeWanted &&
              !WindowDisplayAdapter.cacheBustedDisplayIds.has(activeDisplayId)) {
              WindowDisplayAdapter.scheduleExternalRetry();
            }
          } catch (_) {
            hilog.warn(0x0, TAG, 'Could not update browse orientation for display %{public}d', activeDisplayId);
          }
        }
      } else if (WindowDisplayAdapter.lastBrowseOrientation !== undefined) {
        // Restore module.json5 follow_desktop after exiting forced big-screen landscape.
        try {
          await win.setPreferredOrientation(window.Orientation.FOLLOW_DESKTOP);
          if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
            return;
          }
          WindowDisplayAdapter.lastBrowseOrientation = undefined;
          WindowDisplayAdapter.lastOrientationDisplayId = activeDisplayId;
          WindowDisplayAdapter.cacheBustedDisplayIds.clear();
          WindowDisplayAdapter.clearRetryTimer();
          hilog.info(0x0, TAG, 'Restored follow_desktop orientation on display %{public}d', activeDisplayId);
        } catch (_) {
          hilog.warn(0x0, TAG, 'Could not restore follow_desktop orientation for display %{public}d', activeDisplayId);
        }
      }
    }

    // 3. When projected onto HarmonySpace / car / external wide display in a narrow floating window,
    //    request maximize once per display entry (never fights manual user resizing afterward).
    if (!WindowDisplayAdapter.attached || WindowDisplayAdapter.mainWindow !== win) {
      return;
    }
    if (allowAutoMaximize && decision.shouldAutoMaximize &&
      !WindowDisplayAdapter.autoMaximizedDisplayIds.has(activeDisplayId)) {
      WindowDisplayAdapter.autoMaximizedDisplayIds.add(activeDisplayId);
      try {
        await win.maximize();
        hilog.info(0x0, TAG, 'Auto-maximized window on big display %{public}d (%{public}dx%{public}d vp)',
          activeDisplayId, Math.round(displayWidthVp), Math.round(displayHeightVp));
      } catch (_) {
        // System host may restrict programmatic maximize in some projection modes.
      }
    }
  }
}
