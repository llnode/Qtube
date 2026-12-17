# `@qmart/bug-sdk` v1.1.0 (HarmonyOS NEXT ArkTS HAR)

Lightweight, drop-in HarmonyOS native Bug Collection SDK for Qmart and Q-series apps (`Qly`, `Qodex`, `Qwitter`, `Qflick`, `Qilo`, `Q Push`, `SafeHouse`, etc.).

## What's New in v1.1.0

- **HarmonyOS Native Sheet UI (`bindSheet`)**: Redesigned `QmartBugReporterSheet` with HarmonyOS grouped inset cards, native system symbols, `ToggleType.Switch` diagnostics control, `EdgeEffect.Spring` scrolling, one-tap `pasteboard` ticket copy, and a guaranteed non-clipped sticky bottom capsule CTA bar.
- **Zero-Clip Layout Fix**: Replaced fragile `height('100%')` / `layoutWeight(1)` container assumptions with `Flex(Column)` + `flexShrink(0)` sticky header & footer + `QmartBugSdk.nativeSheetOptions(...)`.
- **Breadcrumbs, Error Capture & Draft Preservation**: Added `QmartBugSdk.addBreadcrumb(...)`, `QmartBugSdk.recordError(...)`, file-size safety checks before upload, clean server error parsing, and in-memory draft preservation.

## 3-Step Integration

### 1. Add dependency in `oh-package.json5`

```json5
{
  "dependencies": {
    "@qmart/bug-sdk": "file:../vendor/qmart-bug-sdk-1.1.0.har"
  }
}
```

### 2. Initialize in `EntryAbility.onCreate()`

```ts
import { QmartBugSdk } from '@qmart/bug-sdk';

QmartBugSdk.init(this.context, {
  endpoint: 'https://mart.qabc.net',
  ingestKey: 'qmb_live_your_app_key_from_qmart_developer_console',
  diagnosticProvider: async () => ({
    currentTab: 'inbox',
    syncState: 'idle',
  }),
});

// Optional: record navigation / state breadcrumbs
QmartBugSdk.addBreadcrumb('nav', 'Opened settings');
```

### 3. Present via HarmonyOS Native `.bindSheet(...)`

```ts
import { QmartBugSdk, QmartBugReporterSheet } from '@qmart/bug-sdk';

@Builder
BugSheetBuilder() {
  QmartBugReporterSheet({
    appDisplayName: 'Qly',
    darkMode: this.darkMode,
    locale: this.locale,
    onClose: () => { this.showBugSheet = false; },
    onSubmitted: (bugKey: string) => {
      console.info(`Submitted Qmart bug: ${bugKey}`);
    },
  })
}

// Attach to your page container:
.bindSheet(
  $$this.showBugSheet,
  this.BugSheetBuilder(),
  QmartBugSdk.nativeSheetOptions(this.darkMode, this.isWideScreen, () => {
    this.showBugSheet = false;
  })
)
```
