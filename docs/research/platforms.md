# Platform research: Windows, Wayland, macOS

Research for Sanguine, 2026-12-23. Order of work: Windows, Wayland, macOS. No X11.

**How the Windows numbers were obtained.** Headers: `C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0`, compiled for x64 with MSVC 14.44.
- Vtable slots come from the compiler's own layout dump (`cl /d1reportAllClassLayout`), compared with the C `Vtbl` structs where the header has them (DXGI, D3D12, UIA, TSF, OLE). They agree. `dcomp.h` and `dwrite*.h` have no C `Vtbl` structs, so the compiler is the only authority there.
- Struct offsets come from the same dump; IIDs and constants were printed by a compiled program.
- **[run]** marks something also executed on this machine (Windows 11 build 26300, RTX 4090) by a C program that used only raw slot numbers. **[infer]** marks a design conclusion that was not run.

## 1. Traps to know first

1. **MSVC reverses overloads.** Overloaded virtuals sit together at the first one's position, in *reverse* declaration order. Counting `dcomp.h` by eye is wrong: `SetOffsetX(IDCompositionAnimation*)` is slot 3 and `SetOffsetX(float)` is slot 4. All tables below have the real order. An override set in a *derived* interface gets new slots; it is not grouped with the base's.
2. **Methods returning a struct** take a hidden pointer as the second argument: `this` in `rcx`, return buffer in `rdx`, real arguments from `r8`; the pointer comes back in `rax`. This holds even for 8-byte structs (`LUID`, descriptor handles), which a plain C function would return in `rax`. Declare them as `T* f(this, T* out, ...)`. **[run]** Marked **†** below. Enums, floats, `HANDLE`, and `UINT64` return normally.
3. **8-byte structs passed by value** (`DWRITE_TEXT_RANGE`, `D2D1_POINT_2F`, `POINT`, `POINTL`, `LUID`, CPU/GPU descriptor handles) go in one *integer* register or stack slot, even when they contain floats. Pass a `u64`. **[run]** for text range and CPU handle.
4. **`QueryInterface` on objects we implement must reject unknown IIDs** with `E_NOINTERFACE` (0x80004002) and set `*out = null`. DWrite asks our text renderer for `IDWriteTextRenderer1`; a stub that always says yes crashes in slot 10. **[run]**
5. Header macros rename methods (`GetMessage` shows up as `GetMessageA`). Names are cosmetic; the slot is what matters.

## 2. Win32 window

### Start-up and DPI
- Call `SetProcessDpiAwarenessContext(-4)` (`DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2`) before any window exists, or better, put `<dpiAwareness>PerMonitorV2</dpiAwareness>` in the manifest.
- Scale = `GetDpiForWindow(hwnd) / 96`. Use `GetSystemMetricsForDpi` and `AdjustWindowRectExForDpi`, never the versions without `ForDpi`.
- [`WM_DPICHANGED`](https://learn.microsoft.com/en-us/windows/win32/hidpi/wm-dpichanged) (0x2E0): `LOWORD(wParam)` = new DPI, `lParam` = `RECT*` suggested rectangle. Apply it exactly with `SetWindowPos(..., SWP_NOZORDER|SWP_NOACTIVATE)` (4|16). `WM_GETDPISCALEDSIZE` (0x2E4) lets us choose a different size.
- `RegisterClassExW` + `CreateWindowExW`: `WS_OVERLAPPEDWINDOW` 0xCF0000 and `WS_EX_NOREDIRECTIONBITMAP` 0x200000 (no GDI surface; needed for a clean transparent DirectComposition window, and it avoids the white flash). Class style 0, `hbrBackground` null.

### Messages to handle

| Message | Value | What to do |
|---|---|---|
| `WM_NCCALCSIZE` / `WM_NCHITTEST` | 0x83 / 0x84 | custom frame, below |
| `WM_WINDOWPOSCHANGED` | 0x47 | single place for size, position, and visibility. If handled without `DefWindowProc`, `WM_SIZE`/`WM_MOVE` are not sent |
| `WM_ERASEBKGND` | 0x14 | return 1 |
| `WM_PAINT` | 0x0F | `ValidateRect`, draw a frame |
| `WM_ENTERSIZEMOVE` / `WM_EXITSIZEMOVE` | 0x231 / 0x232 | modal loop flag |
| `WM_GETMINMAXINFO` | 0x24 | minimum size (`ptMinTrackSize` @24) |
| `WM_SETCURSOR` | 0x20 | if `LOWORD(lParam)==HTCLIENT`, `SetCursor`, return 1 |
| `WM_KEYDOWN/UP`, `WM_SYSKEYDOWN/UP` | 0x100/1, 0x104/5 | keys. Skip `VK_PROCESSKEY` 0xE5 (the IME has it). Pass SYS keys on, or Alt+F4 dies |
| `WM_CHAR` | 0x102 | UTF-16 units; a surrogate pair is two messages |
| `WM_MOUSEWHEEL` / `WM_MOUSEHWHEEL` | 0x20A / 0x20E | position is in *screen* coordinates |
| `WM_POINTER*` | 0x245 update, 0x246 down, 0x247 up | touch and pen |
| `WM_CAPTURECHANGED` | 0x215 | cancel the current drag |
| `WM_SETTINGCHANGE` | 0x1A | `lParam` = L"ImmersiveColorSet": light/dark changed; also rereads scroll and animation settings |
| `WM_DISPLAYCHANGE` | 0x7E | monitor or refresh rate changed |
| `WM_GETOBJECT` | 0x3D | UI Automation, section 6 |
| `WM_IME_*` | below | text input |

### Modal move/size loop
`DefWindowProc` runs its own message loop from [`WM_ENTERSIZEMOVE`](https://learn.microsoft.com/en-us/windows/win32/winmsg/wm-entersizemove) until the mouse is released; menus and `DoDragDrop` do the same. Our loop is not running then, but our `WndProc` is.
- **Request frames through the window, not through the loop.** "Schedule a frame" = `InvalidateRect(hwnd, null, 0)`; `WM_PAINT` draws. Every modal loop dispatches `WM_PAINT`. It works on a `WS_EX_NOREDIRECTIONBITMAP` window, and re-invalidating inside `WM_PAINT` keeps it coming (11,500 in 100 ms without a frame limit) **[run]**. `WM_PAINT` ranks below input, so waiting on the swapchain in the handler should not starve the mouse **[infer]**. A self-posted message does not have that property.
- Draw synchronously inside `WM_WINDOWPOSCHANGED` when the size changed: `ResizeBuffers`, draw, `Present`, before returning. This keeps content close to the border.
- A `SetTimer` tick (10 ms floor) is a fallback, not the frame source.
- Wake with `PostMessageW(hwnd, ...)`, never `PostThreadMessage`: [thread messages are lost in modal loops](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-postthreadmessagea).

### Custom title bar with snap layouts
Recipe from [Windows Terminal](https://github.com/microsoft/terminal/blob/main/src/cascadia/WindowsTerminal/NonClientIslandWindow.cpp) (MIT); first two points **[run]**:
1. Keep `WS_OVERLAPPEDWINDOW`, so shadow, snapping, and animations stay.
2. `WM_NCCALCSIZE` with `wParam != 0`: save `rgrc[0].top`, call `DefWindowProcW`, restore `top`. Left, right, and bottom keep their invisible resize borders. When maximized, instead add `SM_CYSIZEFRAME(33) + SM_CXPADDEDBORDER(92)` to `top`. Return 0. Then `SetWindowPos(SWP_FRAMECHANGED 0x20 | NOMOVE 2 | NOSIZE 1 | NOZORDER 4 | NOACTIVATE 16)`. With an auto-hidden taskbar, leave it a few pixels (`SHAppBarMessage`).
   Measured at 192 DPI: window 100..900, client 113..887, visible frame (`DWMWA_EXTENDED_FRAME_BOUNDS` 9) 111..889; client top = window top.
3. `WM_NCHITTEST` (point in signed screen coordinates): call `DefWindowProc` first for the three real borders. Inside the client: top strip `HTTOP` 12 (corners 13/14), title bar `HTCAPTION` 2, our buttons `HTMINBUTTON` 8, `HTMAXBUTTON` 9, `HTCLOSE` 20, else `HTCLIENT` 1.
4. Returning [`HTMAXBUTTON`](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-snap-layout-menu) over our button is what brings up snap layouts. Snapping also needs a minimum width of at most 500 effective pixels (330 is better).
5. Over those areas we get `WM_NCMOUSEMOVE` 0xA0, `WM_NCLBUTTONDOWN` 0xA1, `WM_NCLBUTTONUP` 0xA2, not client messages. Route them into normal hover and press handling. Swallow down/up on the three buttons (otherwise `DefWindowProc` takes over) and act on up. For leave: `TrackMouseEvent(TME_LEAVE 2 | TME_NONCLIENT 0x10)` gives `WM_NCMOUSELEAVE` 0x2A2.

### Dark title bar and Mica
`DwmSetWindowAttribute(hwnd, attr, &value, 4)`, [attribute list](https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute):

| Attribute | Value | Data | From build |
|---|---|---|---|
| `USE_IMMERSIVE_DARK_MODE` | 20 | BOOL | 22000 |
| `WINDOW_CORNER_PREFERENCE` | 33 | 0 default, 1 none, 2 round, 3 small | 22000 |
| `BORDER_COLOR` / `CAPTION_COLOR` / `TEXT_COLOR` | 34 / 35 / 36 | COLORREF; 0xFFFFFFFE none (border), 0xFFFFFFFF default | 22000 |
| `SYSTEMBACKDROP_TYPE` | 38 | 1 none, 2 Mica, 3 Acrylic, 4 Mica Alt | 22621 |

Mica shows only where our pixels are transparent, so it needs a premultiplied-alpha DirectComposition swapchain and `DwmExtendFrameIntoClientArea` with margins -1. The calls succeed **[run]**, but the look was not checked by eye. Treat failure as "no Mica". Light or dark: `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`, `AppsUseLightTheme`.

### Pointer, touchpad, cursor
- **Mouse through `WM_MOUSE*`, touch and pen through `WM_POINTER*`**, merged into one internal event. `EnableMouseInPointer` is process-wide and irreversible: do not call it. For pointer messages, `GetPointerInfo` / `GetPointerPenInfo`; handling them stops the synthetic mouse messages. Drags: `SetCapture`.
- **Touchpad, first version:** precision touchpads send [`WM_MOUSEWHEEL` with small deltas](https://learn.microsoft.com/en-us/windows/win32/w8cookbook/windows-precision-touchpad-devices), down to 1 instead of 120. Keep the delta as a fraction (`delta/120 * lines * line height`), never round to notches. `SPI_GETWHEELSCROLLLINES` 0x68 (0xFFFFFFFF = page), `SPI_GETWHEELSCROLLCHARS` 0x6C. Pinch arrives as wheel with `MK_CONTROL` 8.
- **Touchpad, second version:** DirectManipulation gives pixel deltas, inertia, and real pinch. [Chromium's helper](https://github.com/chromium/chromium/blob/main/content/browser/renderer_host/direct_manipulation_helper_win.cc): `CoCreateInstance(DirectManipulationManager)`, a fake viewport, configuration `1|2|4|16|32|256|512`, viewport option `MANUALUPDATE` 2. On `DM_POINTERHITTEST` (0x250) with pointer type `PT_TOUCHPAD` 5 call `SetContact`, then `Update` once per frame and read `IDirectManipulationContent::GetContentTransform`. The 26100 SDK has no newer public touchpad gesture API.
- Cursor: `LoadCursorW(null, id)`: arrow 32512, I-beam 32513, wait 32514, NW-SE 32642, NE-SW 32643, W-E 32644, N-S 32645, move 32646, no 32648, hand 32649.

### Clipboard and drag and drop
- `OpenClipboard(hwnd)` (retry a few times; another program may hold it), `GetClipboardData(CF_UNICODETEXT 13)`, `GlobalLock`. To write: `EmptyClipboard`, `GlobalAlloc(GMEM_MOVEABLE 2)`, `SetClipboardData` (the system then owns the memory), `CloseClipboard`. Images `CF_DIBV5` 17 plus registered "PNG"; files `CF_HDROP` 15. Changes: `AddClipboardFormatListener` → `WM_CLIPBOARDUPDATE` 0x31D.
- Drag and drop needs `OleInitialize` (STA) on the window thread. Drop target: `RegisterDragDrop(hwnd, IDropTarget*)`; slots 3 DragEnter, 4 DragOver, 5 DragLeave, 6 Drop (`POINTL` by value). Source: `DoDragDrop` with our `IDataObject` (slots 3 GetData … 8 EnumFormatEtc … 11) and `IDropSource` (3 QueryContinueDrag, 4 GiveFeedback). It is modal.

### IME: IMM32 first, TSF later
IMM32 is a few C functions and messages; Windows bridges it to modern TSF input methods. Do it first.
- `WM_IME_SETCONTEXT` 0x281: clear `ISC_SHOWUICOMPOSITIONWINDOW` 0x80000000 from `lParam`, pass on. We draw the composition; the IME draws candidates.
- `WM_IME_STARTCOMPOSITION` 0x10D: set the candidate position, return 0.
- `WM_IME_COMPOSITION` 0x10F: if `lParam & GCS_RESULTSTR 0x800`, `ImmGetCompositionStringW` → commit. If `GCS_COMPSTR 8`, read preedit, `GCS_COMPATTR 0x10` (0 input, 1 target converted, 2 converted, 3 target not converted), `GCS_COMPCLAUSE 0x20`, `GCS_CURSORPOS 0x80`. Return 0, so no duplicate `WM_IME_CHAR`.
- `WM_IME_ENDCOMPOSITION` 0x10E: drop the preedit.
- Position: `ImmSetCandidateWindow` with `CANDIDATEFORM` {index 0, `CFS_EXCLUDE` 0x80, caret point, caret rectangle}. Turn off for non-text focus: `ImmAssociateContextEx(hwnd, null, 0)`; back on with `IACE_DEFAULT` 0x10. `WM_IME_REQUEST` 0x288 / `IMR_QUERYCHARPOSITION` 6 wants per-character positions.
- **TSF second**, for reconversion, surrounding text, and handwriting. A full `ITextStoreACP2` has 25 own methods. [Windows Terminal](https://github.com/microsoft/terminal/blob/main/src/tsf/Implementation.h) avoids it by implementing only `ITfContextOwner` (slots 3 GetACPFromPoint, 4 GetTextExt, 5 GetScreenExt, 6 GetStatus, 7 GetWnd, 8 GetAttribute), `ITfContextOwnerCompositionSink` (3–5), and `ITfTextEditSink` (3). Start there. Design our text-input interface around TSF's needs now (text by range, rectangle for range, selection), so nothing changes later.

### Loop, waiting, idling
```
loop:
  drain PeekMessageW(PM_REMOVE); leave on WM_QUIT
  n = frame_wanted ? 1 : 0                       // include the swapchain handle only when we want to draw
  timeout = next_timer or INFINITE
  r = MsgWaitForMultipleObjectsEx(n, &waitable, timeout, QS_ALLINPUT 0x1CFF, MWMO_INPUTAVAILABLE 4)
  r == 0 && n == 1  -> draw one frame and Present    // r == n -> messages; 0x102 -> timeout
```
- [`MWMO_INPUTAVAILABLE`](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-msgwaitformultipleobjectsex) is required, or input already seen but not removed does not wake us.
- Each successful wait on the swapchain handle uses up one slot, given back when a frame is shown. After the last present the first wait succeeded and the second timed out **[run]**. So **wait exactly once per Present**; waiting without presenting stalls the next frame. If a wait succeeded but nothing was drawn, remember the slot is held. The modal-loop path must follow the same rule.
- With nothing to do, the wait is `INFINITE` with no handles: 0.00 ms CPU over 2 s, and `PostMessageW` from another thread woke it **[run]**. Pending work goes in our own locked queue; the message only wakes. Coalesce with an atomic flag.
- Stop drawing when minimized, cloaked, or when `Present` returns `DXGI_STATUS_OCCLUDED` 0x087A0001.
- A caret blink is one timer per blink, not continuous frames.
- `DCompositionWaitForCompositorClock(count, handles, ms)` ([build 22000+](https://learn.microsoft.com/en-us/windows/win32/api/dcomp/nf-dcomp-dcompositionwaitforcompositorclock)) suits a separate render thread; it does not wake for messages.

### Swapchain
[Flip model](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/for-best-performance--use-dxgi-flip-model), [waitable](https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains). This works **[run]**: `CreateDXGIFactory2(0)` → `EnumAdapterByGpuPreference(0, MINIMUM_POWER 1)` → `D3D12CreateDevice(FL 11_0 = 0xB000)` → direct queue → `CreateSwapChainForComposition(queue, {w, h, BGRA8 87, 0, {1,0}, usage 0x20, 2 buffers, STRETCH 0, FLIP_DISCARD 4, PREMULTIPLIED 1, flags WAITABLE 0x40})` → QI `IDXGISwapChain3` → `SetMaximumFrameLatency(1)` → DirectComposition device, target, visual, `SetContent`, `SetRoot`, `Commit`.
- [Composition swapchains must use `DXGI_SCALING_STRETCH`](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_2/nf-dxgi1_2-idxgifactory2-createswapchainforcomposition). That page also asks for `FLIP_SEQUENTIAL` 3; `FLIP_DISCARD` was accepted here.
- An opaque window can use `CreateSwapChainForHwnd` with `SCALING_NONE` 1 and `ALPHA_IGNORE` 3; then call `MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER 2)`.
- `ResizeBuffers` needs the same flags, all back-buffer references released, and the GPU finished with them.
- Handle `DXGI_ERROR_DEVICE_REMOVED` 0x887A0005 and `_RESET` 0x887A0007 by rebuilding everything. For tests without a GPU: `EnumWarpAdapter`.

## 3. Vtable indexes

Slots 0/1/2 are always `QueryInterface`/`AddRef`/`Release`. **†** = struct returned through a hidden pointer. Derived interfaces keep every base slot.

**DXGI** (every DXGI object: 3 SetPrivateData, 4 SetPrivateDataInterface, 5 GetPrivateData, 6 GetParent)

| Interface | Slots |
|---|---|
| IDXGIFactory…2 | 7 EnumAdapters, 8 MakeWindowAssociation, 9 GetWindowAssociation, 10 CreateSwapChain, 11 CreateSoftwareAdapter, 12 EnumAdapters1, 13 IsCurrent, 14 IsWindowedStereoEnabled, 15 CreateSwapChainForHwnd, 16 CreateSwapChainForCoreWindow, 17 GetSharedResourceAdapterLuid, 21 RegisterOcclusionStatusWindow, 22 RegisterOcclusionStatusEvent, 23 UnregisterOcclusionStatus, 24 CreateSwapChainForComposition |
| IDXGIFactory3–6 | 25 GetCreationFlags, 26 EnumAdapterByLuid, 27 EnumWarpAdapter, 28 CheckFeatureSupport (5), 29 EnumAdapterByGpuPreference (6) |
| IDXGIAdapter1 | 7 EnumOutputs, 8 GetDesc, 9 CheckInterfaceSupport, 10 GetDesc1 |
| IDXGISwapChain | 7 GetDevice, 8 Present, 9 GetBuffer, 10 SetFullscreenState, 11 GetFullscreenState, 12 GetDesc, 13 ResizeBuffers, 14 ResizeTarget, 15 GetContainingOutput, 16 GetFrameStatistics, 17 GetLastPresentCount |
| IDXGISwapChain1 | 18 GetDesc1, 19 GetFullscreenDesc, 20 GetHwnd, 21 GetCoreWindow, 22 Present1, 23 IsTemporaryMonoSupported, 24 GetRestrictToOutput, 25 SetBackgroundColor, 26 GetBackgroundColor, 27 SetRotation, 28 GetRotation |
| IDXGISwapChain2 | 29 SetSourceSize, 30 GetSourceSize, 31 SetMaximumFrameLatency, 32 GetMaximumFrameLatency, 33 GetFrameLatencyWaitableObject, 34 SetMatrixTransform, 35 GetMatrixTransform |
| IDXGISwapChain3 | 36 GetCurrentBackBufferIndex, 37 CheckColorSpaceSupport, 38 SetColorSpace1, 39 ResizeBuffers1 |

**D3D12** (every D3D12 object below: 3 GetPrivateData, 4 SetPrivateData, 5 SetPrivateDataInterface, 6 SetName; device children: 7 GetDevice)

| Interface | Slots |
|---|---|
| ID3D12Device | 7 GetNodeCount, 8 CreateCommandQueue, 9 CreateCommandAllocator, 10 CreateGraphicsPipelineState, 11 CreateComputePipelineState, 12 CreateCommandList, 13 CheckFeatureSupport, 14 CreateDescriptorHeap, 15 GetDescriptorHandleIncrementSize, 16 CreateRootSignature, 17 CreateConstantBufferView, 18 CreateShaderResourceView, 19 CreateUnorderedAccessView, 20 CreateRenderTargetView, 21 CreateDepthStencilView, 22 CreateSampler, 23 CopyDescriptors, 24 CopyDescriptorsSimple, **25 GetResourceAllocationInfo †**, **26 GetCustomHeapProperties †**, 27 CreateCommittedResource, 28 CreateHeap, 29 CreatePlacedResource, 30 CreateReservedResource, 31 CreateSharedHandle, 32 OpenSharedHandle, 33 OpenSharedHandleByName, 34 MakeResident, 35 Evict, 36 CreateFence, 37 GetDeviceRemovedReason, 38 GetCopyableFootprints, 39 CreateQueryHeap, 40 SetStablePowerState, 41 CreateCommandSignature, 42 GetResourceTiling, **43 GetAdapterLuid †** |
| ID3D12CommandQueue | 8 UpdateTileMappings, 9 CopyTileMappings, 10 ExecuteCommandLists, 11 SetMarker, 12 BeginEvent, 13 EndEvent, 14 Signal, 15 Wait, 16 GetTimestampFrequency, 17 GetClockCalibration, **18 GetDesc †** |
| ID3D12CommandAllocator | 8 Reset |
| ID3D12Fence | 8 GetCompletedValue (u64), 9 SetEventOnCompletion, 10 Signal |
| ID3D12Resource | 8 Map, 9 Unmap, **10 GetDesc †**, 11 GetGPUVirtualAddress (u64), 12 WriteToSubresource, 13 ReadFromSubresource, 14 GetHeapProperties |
| ID3D12DescriptorHeap | **8 GetDesc †**, **9 GetCPUDescriptorHandleForHeapStart †**, **10 GetGPUDescriptorHandleForHeapStart †** |
| ID3D12GraphicsCommandList | 8 GetType, 9 Close, 10 Reset, 11 ClearState, 12 DrawInstanced, 13 DrawIndexedInstanced, 14 Dispatch, 15 CopyBufferRegion, 16 CopyTextureRegion, 17 CopyResource, 18 CopyTiles, 19 ResolveSubresource, 20 IASetPrimitiveTopology, 21 RSSetViewports, 22 RSSetScissorRects, 23 OMSetBlendFactor, 24 OMSetStencilRef, 25 SetPipelineState, 26 ResourceBarrier, 27 ExecuteBundle, 28 SetDescriptorHeaps, 29/30 Set{Compute,Graphics}RootSignature, 31/32 …RootDescriptorTable, 33/34 …Root32BitConstant, 35/36 …Root32BitConstants, 37/38 …RootConstantBufferView, 39/40 …RootShaderResourceView, 41/42 …RootUnorderedAccessView (odd = compute, even = graphics), 43 IASetIndexBuffer, 44 IASetVertexBuffers, 45 SOSetTargets, 46 OMSetRenderTargets, 47 ClearDepthStencilView, 48 ClearRenderTargetView, 49/50 ClearUnorderedAccessView{Uint,Float}, 51 DiscardResource, 52 BeginQuery, 53 EndQuery, 54 ResolveQueryData, 55 SetPredication, 56 SetMarker, 57 BeginEvent, 58 EndEvent, 59 ExecuteIndirect |
| ID3D12Debug | (IUnknown) 3 EnableDebugLayer; Debug1: 4 SetEnableGPUBasedValidation, 5 SetEnableSynchronizedCommandQueueValidation |
| ID3D12InfoQueue | (IUnknown) 3 SetMessageCountLimit, 4 ClearStoredMessages, 5 GetMessage, 8 GetNumStoredMessages, 12 AddStorageFilterEntries, 17 PushStorageFilter, 18 PopStorageFilter, 30 SetBreakOnCategory, 31 SetBreakOnSeverity, 32 SetBreakOnID, 36 SetMuteDebugOutput; InfoQueue1: 38 RegisterMessageCallback, 39 UnregisterMessageCallback |

**DirectComposition**

| Interface | Slots |
|---|---|
| IDCompositionDevice | 3 Commit, 4 WaitForCommitCompletion, 5 GetFrameStatistics, 6 CreateTargetForHwnd, 7 CreateVisual, 8 CreateSurface, 9 CreateVirtualSurface, 10 CreateSurfaceFromHandle, 11 CreateSurfaceFromHwnd, 12–16 Create{Translate,Scale,Rotate,Skew,Matrix}Transform, 17 CreateTransformGroup, 23 CreateEffectGroup, 24 CreateRectangleClip, 25 CreateAnimation, 26 CheckDeviceState |
| IDCompositionTarget | 3 SetRoot |
| IDCompositionVisual | 3 SetOffsetX(anim), **4 SetOffsetX(float)**, 5 SetOffsetY(anim), **6 SetOffsetY(float)**, 7 SetTransform(obj), **8 SetTransform(matrix\*)**, 9 SetTransformParent, 10 SetEffect, 11 SetBitmapInterpolationMode, 12 SetBorderMode, 13 SetClip(obj), **14 SetClip(rect\*)**, 15 SetContent, 16 AddVisual, 17 RemoveVisual, 18 RemoveAllVisuals, 19 SetCompositeMode |

`IDCompositionDevice2/3` and `IDCompositionDesktopDevice` have a *different* order (6 CreateVisual, 24 CreateTargetForHwnd on DesktopDevice). Use the plain device from `DCompositionCreateDevice(null, iid, out)`.

**DirectWrite**

| Interface | Slots |
|---|---|
| IDWriteFactory | 3 GetSystemFontCollection, 4 CreateCustomFontCollection, 5/6 (Un)RegisterFontCollectionLoader, 7 CreateFontFileReference, 8 CreateCustomFontFileReference, 9 CreateFontFace, 10 CreateRenderingParams, 11 CreateMonitorRenderingParams, 12 CreateCustomRenderingParams, 13/14 (Un)RegisterFontFileLoader, 15 CreateTextFormat, 16 CreateTypography, 17 GetGdiInterop, 18 CreateTextLayout, 19 CreateGdiCompatibleTextLayout, 20 CreateEllipsisTrimmingSign, 21 CreateTextAnalyzer, 22 CreateNumberSubstitution, 23 CreateGlyphRunAnalysis |
| …Factory1 / 2 | 24 GetEudcFontCollection, 25 CreateCustomRenderingParams / 26 GetSystemFontFallback, 27 CreateFontFallbackBuilder, 28 TranslateColorGlyphRun, 29 CreateCustomRenderingParams, **30 CreateGlyphRunAnalysis** (grid fit + antialias mode: gives grayscale) |
| …Factory3 | 31 CreateGlyphRunAnalysis (RENDERING_MODE1), 32 CreateCustomRenderingParams, 33 CreateFontFaceReference(file), 34 CreateFontFaceReference(path), 35 GetSystemFontSet, 36 CreateFontSetBuilder, 37 CreateFontCollectionFromFontSet, 38 GetSystemFontCollection, 39 GetFontDownloadQueue |
| …Factory4 | 40 TranslateColorGlyphRun (image formats), 41 ComputeGlyphOrigins (3 arguments), 42 ComputeGlyphOrigins (5 arguments) |
| IDWriteFontCollection | 3 GetFontFamilyCount, 4 GetFontFamily, 5 FindFamilyName, 6 GetFontFromFontFace |
| IDWriteFontFamily / IDWriteFont | 3 GetFontCollection, 4 GetFontCount, 5 GetFont, 6 GetFamilyNames, 7 GetFirstMatchingFont, 8 GetMatchingFonts / 3 GetFontFamily, 4 GetWeight, 5 GetStretch, 6 GetStyle, 7 IsSymbolFont, 8 GetFaceNames, 9 GetInformationalStrings, 10 GetSimulations, 11 GetMetrics, 12 HasCharacter, 13 CreateFontFace |
| IDWriteFontFace | 3 GetType, 4 GetFiles, 5 GetIndex, 6 GetSimulations, 7 IsSymbolFont, 8 GetMetrics (out pointer, not †), 9 GetGlyphCount, 10 GetDesignGlyphMetrics, 11 GetGlyphIndices, 12 TryGetFontTable, 13 ReleaseFontTable, 14 GetGlyphRunOutline, 15 GetRecommendedRenderingMode, 16 GetGdiCompatibleMetrics, 17 GetGdiCompatibleGlyphMetrics; FontFace1: 23 GetDesignGlyphAdvances; FontFace2: 30 IsColorFont, 31 GetColorPaletteCount, 32 GetPaletteEntryCount, 33 GetPaletteEntries |
| IDWriteTextFormat | 3 SetTextAlignment, 4 SetParagraphAlignment, 5 SetWordWrapping, 6 SetReadingDirection, 7 SetFlowDirection, 8 SetIncrementalTabStop, 9 SetTrimming, 10 SetLineSpacing, 11–18 matching getters, 19 GetFontCollection, 20 GetFontFamilyNameLength, 21 GetFontFamilyName, 22 GetFontWeight, 23 GetFontStyle, 24 GetFontStretch, 25 GetFontSize, 26 GetLocaleNameLength, 27 GetLocaleName |
| IDWriteTextLayout (after TextFormat) | 28 SetMaxWidth, 29 SetMaxHeight, 30 SetFontCollection, 31 SetFontFamilyName, 32 SetFontWeight, 33 SetFontStyle, 34 SetFontStretch, 35 SetFontSize, 36 SetUnderline, 37 SetStrikethrough, 38 SetDrawingEffect, 39 SetInlineObject, 40 SetTypography, 41 SetLocaleName, 42 GetMaxWidth, 43 GetMaxHeight, 44–57 per-position getters, 58 Draw, 59 GetLineMetrics, 60 GetMetrics, 61 GetOverhangMetrics, 62 GetClusterMetrics, 63 DetermineMinWidth, 64 HitTestPoint, 65 HitTestTextPosition, 66 HitTestTextRange |
| IDWriteTextAnalyzer | 3 AnalyzeScript, 4 AnalyzeBidi, 5 AnalyzeNumberSubstitution, 6 AnalyzeLineBreakpoints, 7 GetGlyphs, 8 GetGlyphPlacements, 9 GetGdiCompatibleGlyphPlacements |
| …Analyzer1 / 2 | 10 ApplyCharacterSpacing, 11 GetBaseline, 12 AnalyzeVerticalGlyphOrientation, 13 GetGlyphOrientationTransform, 14 GetScriptProperties, 15 GetTextComplexity, 16 GetJustificationOpportunities, 17 JustifyGlyphAdvances, 18 GetJustifiedGlyphs / 19 GetGlyphOrientationTransform, 20 GetTypographicFeatures, 21 CheckTypographicFeature |
| IDWriteFontFallback | 3 MapCharacters |
| IDWriteGlyphRunAnalysis | 3 GetAlphaTextureBounds, 4 CreateAlphaTexture, 5 GetAlphaBlendParams |
| **We implement:** IDWriteTextRenderer | 3 IsPixelSnappingDisabled, 4 GetCurrentTransform, 5 GetPixelsPerDip, 6 DrawGlyphRun, 7 DrawUnderline, 8 DrawStrikethrough, 9 DrawInlineObject (3–5 are IDWritePixelSnapping) |
| **We implement:** IDWriteTextAnalysisSource | 3 GetTextAtPosition, 4 GetTextBeforePosition, 5 GetParagraphReadingDirection, 6 GetLocaleName, 7 GetNumberSubstitution |
| **We implement:** IDWriteTextAnalysisSink | 3 SetScriptAnalysis, 4 SetLineBreakpoints, 5 SetBidiLevel, 6 SetNumberSubstitution |

No D3D12 command list, DXGI, DirectComposition, or DirectWrite method listed here returns a struct by value except those marked †.

Glyph bitmaps **[run]**: slot 30 of Factory4 with `NATURAL_SYMMETRIC` 5, measuring `NATURAL` 0, grid fit 0, antialias `GRAYSCALE` 1, then bounds and texture of type `ALIASED_1x1` 0 → one byte of coverage per pixel. Check for empty bounds first: a space makes `CreateAlphaTexture` fail with `E_INVALIDARG`. For a right-to-left run, `DrawGlyphRun`'s x is the *right* edge. Colour glyphs: `TranslateColorGlyphRun` returns `DWRITE_E_NOCOLOR` 0x8898500C for ordinary runs.

**DirectManipulation:** Manager 3 Activate, 4 Deactivate, 7 GetUpdateManager, 8 CreateViewport; UpdateManager 5 Update; Viewport 3 Enable, 5 SetContact, 12 SetViewportRect, 13 ZoomToRect, 16 GetPrimaryContent, 19 SetViewportOptions, 22 ActivateConfiguration, 25 AddEventHandler, 29 Stop, 30 Abandon; Content 9 GetContentTransform; event handler (ours) 3 OnViewportStatusChanged, 4 OnViewportUpdated, 5 OnContentUpdated.

## 4. IIDs as memory bytes (16 bytes, hexadecimal, in order)

| Interface | Bytes | Interface | Bytes |
|---|---|---|---|
| IUnknown | 0000000000000000c000000000000046 | IDXGIFactory2 | 1c3ac85072e0484c87b03630fa36a6d0 |
| IDXGIFactory4 | 02eac61b36ef4f46bf0c21ca39e5168a | IDXGIFactory5 | f5e1327665eeca4d87fd84cd75f8838d |
| IDXGIFactory6 | 4f69b6c109ffa944b03c77900a0a1d17 | IDXGIAdapter1 | 618f03293938264691fd086879011a05 |
| IDXGISwapChain1 | f7450a79420d7648983a0a55cfe6f4aa | IDXGISwapChain2 | c42abea89f194649b33179599fb98de7 |
| IDXGISwapChain3 | db9bd994f8f1b04ab2367da0170edab1 | ID3D12Device | f1199818b61d574bbe541821339b85f7 |
| ID3D12CommandQueue | a670c80e7e5d224c8cfc5baae07616ed | ID3D12CommandAllocator | e4de026159af094bb999b44d73f09b24 |
| ID3D12GraphicsCommandList | 0f0d165b1bac85418ba8b3ae42a5a455 | ID3D12Fence | cf3d750ad8c4914badf6be5a60d95a76 |
| ID3D12Resource | be4264692ea75940bc795b5c98040fad | ID3D12DescriptorHeap | 1d47fb8e6c61494f90f7127bb763fa51 |
| ID3D12RootSignature | 666b4ac5df72e84e8be5a946a1429214 | ID3D12PipelineState | f3305a7624f66f4ca828ace948622445 |
| ID3D12InfoQueue | 0ba9420787c33f48b94630a7e4e61458 | ID3D12InfoQueue1 | 88dd522884b40c4cb6b167168500e600 |
| ID3D12Debug | b788443446684b47b989f027448245e0 | ID3D12Debug1 | caa4faaffe638e4db8ad159000af4304 |
| IDCompositionDevice | 3aa97ec3aae70d45b16f9746cb0407f3 | IDCompositionTarget | 4cd0cdea7e11174e88f4d1b12b0e3d89 |
| IDCompositionVisual | 9d05934d7b0951469a60f0f25116e2f3 | IDWriteFactory | 5aee59b838d85b4ba2e81adc7d93db48 |
| IDWriteFactory1 | 992f5730c6dadb41a16e0486307e606a | IDWriteFactory2 | 60fc390444ca94498dee3a9af7b732ec |
| IDWriteFactory3 | c3411b9abbd36a4687fcfe67556a3b65 | IDWriteFactory4 | d35b0b4b970749458ac5fe915cc53856 |
| IDWriteFontCollection | 02ee4ca8ea3eee4ea82787c1a02a0fcc | IDWriteFontFace | 4d80495f2470434dbfa9d25984f53849 |
| IDWriteFontFace1 | b4fd1ea7db9f3848ad90cfc3be8c3daf | IDWriteFontFace2 | ff68b7d8bc64664e982bec8e87f693f7 |
| IDWriteTextFormat | 1868909cd731d34fa1517c5e225db55a | IDWriteTextLayout | 37707353146d0b419bfe0b182bb70961 |
| IDWriteTextAnalyzer | 3e16e6b7467fb44384b3e4e6249c365d | IDWriteTextAnalyzer1 | 00d8da801fe2834e96cebfcce500db7c |
| IDWriteTextAnalyzer2 | f39f3a559356f74db52b74806f7f2eb9 | IDWriteFontFallback | f908a0efa1f7bf48b05cf224713cc0ff |
| IDWriteGlyphRunAnalysis | f7db977d85e0d44281e36a883bded118 | IDWriteTextRenderer | 35818aefc65cfe458825c5a0724eb819 |
| IDWritePixelSnapping | daa2f3eaf4ec244db644b34f6842024b | IDWriteTextAnalysisSource | 581a8e689450c847adc8fbcea60ae92b |
| IDWriteTextAnalysisSink | 44cd1058a00c0147b3fabec5182ae4f6 | IDWriteInlineObject | e3fd39836f10ab4783731c6295eb10b3 |
| IDropTarget | 2201000000000000c000000000000046 | IDropSource | 2101000000000000c000000000000046 |
| IDataObject | 0e01000000000000c000000000000046 | IEnumFORMATETC | 0301000000000000c000000000000046 |
| IRawElementProviderSimple | d168ddd6fd86324386669abedea2d24c | IRawElementProviderFragment | a83d06f759839c439297bbc5299a7d87 |
| IRawElementProviderFragmentRoot | a5e20c628faba94086cbde3c75599b58 | IRawElementProviderAdviseEvents | 7bb207a46d0f27449292473c7bf93258 |
| IInvokeProvider | 4bb2fc548ee1a247b4d3eccbe77599a2 | IToggleProvider | d00bd056f4c43c43a8361a52a57e0892 |
| IValueProvider | 805193c7b36f0142b1747df73adbf64a | ITextProvider | 2cc98935f363674399bbada653b77cf2 |
| ITextRangeProvider | 7bad475355c3f846aff5909033582f63 | ITextStoreACP2 | 9fd86af8e45f8d4bbb9fef3797a84f1f |
| ITfThreadMgr | 01e880aa2120d21193e00060b067b86e | ITfContextOwner | 0ce880aa2120d21193e00060b067b86e |
| ITfContextOwnerCompositionSink | 40aa205f7ab5344f96ab3576f377cc79 | ITfTextEditSink | 09d42781d3cc8346967ab43d5b482bf7 |
| CLSID DirectManipulationManager | b611e2545036754f8334fa359598e1c5 | IDirectManipulationManager | b4d3f5fbc770634193225a6f660d6fbc |
| IDirectManipulationUpdateManager | fd62aeb034bee7469caad361facbb9cc | IDirectManipulationViewport | 3d5ab828a060bd489ba15ce8d9ea3a6d |
| IDirectManipulationViewportEventHandler | da2121959fd6f945b0f9f23944321a6d | | |

## 5. Struct layouts (x64, `field@offset`, size in brackets)

**Window**
- `WNDCLASSEXW` [80] cbSize@0 style@4 lpfnWndProc@8 cbClsExtra@16 cbWndExtra@20 hInstance@24 hIcon@32 hCursor@40 hbrBackground@48 lpszMenuName@56 lpszClassName@64 hIconSm@72
- `MSG` [48] hwnd@0 message@8 wParam@16 lParam@24 time@32 pt@36 · `CREATESTRUCTW` [80] lpCreateParams@0
- `NCCALCSIZE_PARAMS` [56] rgrc[3]@0 lppos@48 · `MINMAXINFO` [40] ptMaxSize@8 ptMaxPosition@16 ptMinTrackSize@24 ptMaxTrackSize@32
- `WINDOWPOS` [40] hwnd@0 hwndInsertAfter@8 x@16 y@20 cx@24 cy@28 flags@32 · `MONITORINFO` [40] cbSize@0 rcMonitor@4 rcWork@20 dwFlags@36
- `WINDOWPLACEMENT` [44] length@0 flags@4 showCmd@8 ptMinPosition@12 ptMaxPosition@20 rcNormalPosition@28 · `TRACKMOUSEEVENT` [24] cbSize@0 dwFlags@4 hwndTrack@8 dwHoverTime@16
- `POINTER_INFO` [96] pointerType@0 pointerId@4 frameId@8 pointerFlags@12 sourceDevice@16 hwndTarget@24 ptPixelLocation@32 ptHimetricLocation@40 ptPixelLocationRaw@48 dwTime@64 historyCount@68 dwKeyStates@76 PerformanceCount@80 ButtonChangeType@88
- `POINTER_PEN_INFO` [120] pointerInfo@0 penFlags@96 penMask@100 pressure@104 rotation@108 tiltX@112 tiltY@116 · `POINTER_TOUCH_INFO` [144] rcContact@104 orientation@136 pressure@140
- `COMPOSITIONFORM` [28] dwStyle@0 ptCurrentPos@4 rcArea@12 · `CANDIDATEFORM` [32] dwIndex@0 dwStyle@4 ptCurrentPos@8 rcArea@16
- `IMECHARPOSITION` [36] dwSize@0 dwCharPos@4 pt@8 cLineHeight@16 rcDocument@20
- `FORMATETC` [32] cfFormat@0 ptd@8 dwAspect@16 lindex@20 tymed@24 · `STGMEDIUM` [24] tymed@0 handle@8 pUnkForRelease@16 · `DROPFILES` [20] pFiles@0 pt@4 fNC@12 fWide@16
- `VARIANT` [24] vt@0 value@8 · `UiaRect` [32] 4 doubles: left top width height

**DXGI and D3D12**
- `DXGI_SWAP_CHAIN_DESC1` [48] Width@0 Height@4 Format@8 Stereo@12 SampleDesc{Count@16 Quality@20} BufferUsage@24 BufferCount@28 Scaling@32 SwapEffect@36 AlphaMode@40 Flags@44
- `DXGI_ADAPTER_DESC1` [312] Description@0 (128 wchar) VendorId@256 DeviceId@260 DedicatedVideoMemory@272 AdapterLuid@296 Flags@304 (2 = software)
- `D3D12_COMMAND_QUEUE_DESC` [16] Type@0 Priority@4 Flags@8 NodeMask@12 · `D3D12_DESCRIPTOR_HEAP_DESC` [16] Type@0 NumDescriptors@4 Flags@8 NodeMask@12
- `D3D12_HEAP_PROPERTIES` [20] Type@0 CPUPageProperty@4 MemoryPoolPreference@8 CreationNodeMask@12 VisibleNodeMask@16
- `D3D12_RESOURCE_DESC` [56] Dimension@0 Alignment@8 Width@16(u64) Height@24 DepthOrArraySize@28(u16) MipLevels@30(u16) Format@32 SampleDesc@36 Layout@44 Flags@48
- `D3D12_RESOURCE_BARRIER` [32] Type@0 Flags@4 then transition: pResource@8 Subresource@16 StateBefore@20 StateAfter@24
- `D3D12_TEXTURE_COPY_LOCATION` [48] pResource@0 Type@8 then SubresourceIndex@16, or footprint: Offset@16 Format@24 Width@28 Height@32 Depth@36 RowPitch@40
- `D3D12_ROOT_SIGNATURE_DESC` [40] NumParameters@0 pParameters@8 NumStaticSamplers@16 pStaticSamplers@24 Flags@32
- `D3D12_ROOT_PARAMETER` [32] ParameterType@0 union@8 (table: count@8 pRanges@16; constants: register@8 space@12 count@16) ShaderVisibility@24 · `D3D12_DESCRIPTOR_RANGE` [20] RangeType@0 NumDescriptors@4 BaseShaderRegister@8 RegisterSpace@12 Offset@16
- `D3D12_STATIC_SAMPLER_DESC` [52] Filter@0 AddressU@4 V@8 W@12 MipLODBias@16 MaxAnisotropy@20 ComparisonFunc@24 BorderColor@28 MinLOD@32 MaxLOD@36 ShaderRegister@40 RegisterSpace@44 ShaderVisibility@48
- `D3D12_GRAPHICS_PIPELINE_STATE_DESC` [656] pRootSignature@0 VS@8 PS@24 DS@40 HS@56 GS@72 (each: pointer, size) StreamOutput@88 BlendState@120 SampleMask@448 RasterizerState@452 DepthStencilState@496 InputLayout@552 (pointer, count) IBStripCutValue@568 PrimitiveTopologyType@572 NumRenderTargets@576 RTVFormats[8]@580 DSVFormat@612 SampleDesc@616 NodeMask@624 CachedPSO@632 Flags@648
- `D3D12_BLEND_DESC` [328] AlphaToCoverageEnable@0 IndependentBlendEnable@4 RenderTarget[8]@8, each [40]: BlendEnable@0 LogicOpEnable@4 SrcBlend@8 DestBlend@12 BlendOp@16 SrcBlendAlpha@20 DestBlendAlpha@24 BlendOpAlpha@28 LogicOp@32 WriteMask@36(u8)
- `D3D12_RASTERIZER_DESC` [44] FillMode@0 CullMode@4 FrontCCW@8 DepthBias@12 Clamp@16 SlopeScaled@20 DepthClipEnable@24 MultisampleEnable@28 AntialiasedLine@32 ForcedSampleCount@36 ConservativeRaster@40
- `D3D12_INPUT_ELEMENT_DESC` [32] SemanticName@0 SemanticIndex@8 Format@12 InputSlot@16 AlignedByteOffset@20 InputSlotClass@24 InstanceDataStepRate@28
- `D3D12_VERTEX_BUFFER_VIEW` [16] BufferLocation@0 SizeInBytes@8 StrideInBytes@12 · `D3D12_INDEX_BUFFER_VIEW` [16] … Format@12 · `D3D12_VIEWPORT` [24] 6 floats
- `D3D12_SHADER_RESOURCE_VIEW_DESC` [40] Format@0 ViewDimension@4 Shader4ComponentMapping@8 (default 5768) union@16 · `D3D12_RENDER_TARGET_VIEW_DESC` [24] Format@0 ViewDimension@4 union@8
- `D3D12_MESSAGE` [32] Category@0 Severity@4 (0 corruption, 1 error, 2 warning) ID@8 pDescription@16 DescriptionByteLength@24
- Constants: states PRESENT 0, RENDER_TARGET 4, PIXEL_SHADER_RESOURCE 0x80, COPY_DEST 0x400, COPY_SOURCE 0x800, GENERIC_READ 0xAC3 · heap DEFAULT 1, UPLOAD 2, READBACK 3 · descriptor heap CBV_SRV_UAV 0, SAMPLER 1, RTV 2; SHADER_VISIBLE 1 · dimension BUFFER 1, TEXTURE2D 3 · layout ROW_MAJOR 1 · copy type SUBRESOURCE 0, FOOTPRINT 1 · texture row pitch alignment 256 · topology list 4, strip 5

**DirectWrite**
- `DWRITE_GLYPH_RUN` [48] fontFace@0 fontEmSize@8 glyphCount@12 glyphIndices@16 glyphAdvances@24 glyphOffsets@32 isSideways@40 bidiLevel@44
- `DWRITE_GLYPH_RUN_DESCRIPTION` [40] localeName@0 string@8 stringLength@16 clusterMap@24 textPosition@32 · `DWRITE_GLYPH_OFFSET` [8] advance@0 ascender@4
- `DWRITE_FONT_METRICS` [20] u16/i16 fields: designUnitsPerEm@0 ascent@2 descent@4 lineGap@6 capHeight@8 xHeight@10 underlinePosition@12 underlineThickness@14 strikethroughPosition@16 strikethroughThickness@18
- `DWRITE_GLYPH_METRICS` [28] leftSideBearing@0 advanceWidth@4 rightSideBearing@8 topSideBearing@12 advanceHeight@16 bottomSideBearing@20 verticalOriginY@24
- `DWRITE_TEXT_METRICS` [36] left@0 top@4 width@8 widthIncludingTrailingWhitespace@12 height@16 layoutWidth@20 layoutHeight@24 maxBidiReorderingDepth@28 lineCount@32
- `DWRITE_LINE_METRICS` [24] length@0 trailingWhitespaceLength@4 newlineLength@8 height@12 baseline@16 isTrimmed@20 · `DWRITE_CLUSTER_METRICS` [8] width@0 length@4(u16) flags@6
- `DWRITE_HIT_TEST_METRICS` [36] textPosition@0 length@4 left@8 top@12 width@16 height@20 bidiLevel@24 isText@28 isTrimmed@32 · `DWRITE_UNDERLINE` [40] width@0 thickness@4 offset@8 runHeight@12
- `DWRITE_SCRIPT_ANALYSIS` [8] script@0(u16) shapes@4 · `DWRITE_SHAPING_TEXT_PROPERTIES` [2] · `DWRITE_SHAPING_GLYPH_PROPERTIES` [2] · `DWRITE_MATRIX` [24] 6 floats

## 6. UI Automation

**On demand: yes [run].** A test program did not have `uiautomationcore.dll` loaded until a client in another process asked. It then loaded the DLL inside `WM_GETOBJECT` and answered, and the client read the window and a child button correctly. Every call arrived on the UI thread.

- [`WM_GETOBJECT`](https://github.com/MicrosoftDocs/win32/blob/docs/desktop-src/WinAuto/uiauto-howto-expose-serverside-uiautomation-provider.md) (0x3D) with `(i32)lParam == UiaRootObjectId (-25)`: `LoadLibrary`, then return `UiaReturnRawElementProvider(hwnd, wParam, lParam, root)`. Pass other values to `DefWindowProc`.
- `WM_DESTROY`: if loaded, [`UiaReturnRawElementProvider(hwnd, 0, 0, null)`](https://learn.microsoft.com/en-us/windows/win32/api/uiautomationcoreapi/nf-uiautomationcoreapi-uiareturnrawelementprovider), then `UiaDisconnectProvider`.
- Build and update the accessibility tree only after the first `WM_GETOBJECT`; raise events only then. `UiaClientsAreListening()` is not a good trigger: it returned TRUE here with no client of ours, and calling it already loads the DLL.

**Least implementation**, one COM object per element with three vtable pointers:

| Interface | Slots | Return |
|---|---|---|
| IRawElementProviderSimple | 3 get_ProviderOptions | `ServerSide 2 \| UseComThreading 0x20` = 0x22: calls come to the UI thread (needs `CoInitializeEx` STA) |
| | 4 GetPatternProvider | null unless the element has that pattern |
| | 5 GetPropertyValue | fill `VARIANT`; `VT_EMPTY` 0 for unknown. Minimum: ControlType 30003, Name 30005; then HasKeyboardFocus 30008, IsKeyboardFocusable 30009, IsEnabled 30010, AutomationId 30011 |
| | 6 get_HostRawElementProvider | root: `UiaHostProviderFromHwnd`; others null |
| IRawElementProviderFragment | 3 Navigate | parent 0, next 1, previous 2, first child 3, last child 4 |
| | 4 GetRuntimeId | root null; others `SAFEARRAY` of i32 {`UiaAppendRuntimeId` 3, stable id} |
| | 5 get_BoundingRectangle | physical *screen* pixels, doubles |
| | 6 GetEmbeddedFragmentRoots, 7 SetFocus, 8 get_FragmentRoot | null, focus, root |
| IRawElementProviderFragmentRoot (root) | 3 ElementProviderFromPoint(double x, double y), 4 GetFocus | deepest element; focused element |

Then patterns: Invoke 10000 (3 Invoke), Value 10002 (3 SetValue, 4 get_Value, 5 get_IsReadOnly), Toggle 10015 (3 Toggle, 4 get_ToggleState), then scroll, selection, and range value. Text 10014 (`ITextProvider` 6 methods, `ITextRangeProvider` 18) is needed for text fields to be usable with a screen reader and is the largest piece. Events: `UiaRaiseAutomationEvent(focus 20005)`, `UiaRaiseAutomationPropertyChangedEvent`, `UiaRaiseStructureChangedEvent`. Control types: button 50000, edit 50004, text 50020, window 50032, pane 50033. Providers can outlive the widget: hold an id and return `UIA_E_ELEMENTNOTAVAILABLE` 0x80040201 when it is gone.

## 7. Wayland

### Decision: use libwayland-client, not the raw wire
[The wire format](https://wayland.freedesktop.org/docs/book/Protocol.html) is simple: object id (u32), then `size<<16 | opcode` (u32), then 4-byte-aligned arguments; strings carry a length including the NUL; file descriptors travel as `SCM_RIGHTS`. Client ids 2–0xFEFFFFFF. A 25-line script listed WSLg's globals this way **[run]**.

But `VK_KHR_wayland_surface` [must be given a valid `wl_display*` and `wl_surface*`](https://docs.vulkan.org/refpages/latest/refpages/source/VkWaylandSurfaceCreateInfoKHR.html), and the driver calls libwayland on them. Mesa's driver here imports `wl_proxy_marshal_flags`, `wl_display_create_queue`, and 19 other libwayland functions **[run]**. A hand-made struct cannot work.

| Option | Cost |
|---|---|
| **A. `dlopen("libwayland-client.so.0")` and call its C functions (recommended)** | Needs `wl_interface` tables, which we generate in Blood from the XML. Vulkan's own swapchain works. Present wherever a Wayland desktop is |
| B. Raw wire, own swapchain | No WSI: export Vulkan images as dmabuf (`VK_EXT_external_memory_dma_buf`, `VK_EXT_image_drm_format_modifier`), attach through `zwp_linux_dmabuf_v1`, synchronise with `linux-drm-syncobj-v1`, manage modifiers and buffer release ourselves, plus an `wl_shm` path. Fails on WSLg, which has no dmabuf |
| C. Raw wire for windows, libwayland for Vulkan | Impossible: objects belong to one connection |

Needed from libwayland: `wl_display_connect`, `_disconnect`, `_get_fd`, `_dispatch_pending`, `_prepare_read`, `_read_events`, `_cancel_read`, `_flush`, `_roundtrip`, `_get_error`, `wl_proxy_marshal_flags` (variadic; or `wl_proxy_marshal_array_flags`, which takes a `wl_argument*` and avoids variadics), `wl_proxy_add_listener`, `_destroy`, `_get_version`, `_set_user_data`. The generator emits, per interface, `wl_interface {name*, i32 version, i32 method_count, methods*, i32 event_count, events*}` and `wl_message {name*, signature*, types**}`; a listener is an array of static function pointers in event order. libwayland exports the core tables (`wl_surface_interface` and so on); all others are ours.

### Protocols (opcodes in XML order; `@n` = since version n)

| Protocol | Use | Requests | Events |
|---|---|---|---|
| `wl_surface` | window contents | 0 destroy, 1 attach, 3 frame, 4 set_opaque_region, 5 set_input_region, 6 commit, 8 set_buffer_scale, 9 damage_buffer | 0 enter, 1 leave, 2 preferred_buffer_scale@6 |
| `xdg_wm_base` | shell | 1 create_positioner, 2 get_xdg_surface, 3 pong | 0 ping (must answer) |
| `xdg_surface` | configure | 1 get_toplevel, 2 get_popup, 3 set_window_geometry, 4 ack_configure | 0 configure |
| `xdg_toplevel` | window | 2 set_title, 3 set_app_id, 4 show_window_menu, 5 move, 6 resize, 7/8 set_max/min_size, 9–13 maximize, fullscreen, minimize | 0 configure, 1 close, 2 configure_bounds@4, 3 wm_capabilities@5 |
| `xdg_popup` / `xdg_positioner` | menus, tooltips | 1 grab, 2 reposition@3 | 0 configure, 1 popup_done |
| `zxdg_decoration_manager_v1` | ask for server decorations | toplevel: 1 set_mode (2 = server), 2 unset_mode | 0 configure(mode) |
| `wp_fractional_scale_v1` + `wp_viewport` | scale | viewport: 1 set_source, 2 set_destination | 0 preferred_scale |
| `wl_seat` | input | 0 get_pointer, 1 get_keyboard, 2 get_touch | pointer: enter, leave, motion, button, axis, frame@5, axis_source@5, axis_stop@5, axis_discrete@5, axis_value120@8, axis_relative_direction@9 |
| `zwp_text_input_v3` | IME | 1 enable, 2 disable, 3 set_surrounding_text, 5 set_content_type, 6 set_cursor_rectangle, 7 commit | 2 preedit_string, 3 commit_string, 4 delete_surrounding_text, 5 done |
| `wp_cursor_shape_device_v1` | cursor | 1 set_shape(serial, shape) | |
| `wl_data_device` | clipboard, drag | 0 start_drag, 1 set_selection | 0 data_offer, 1 enter, 2 leave, 3 motion, 4 drop, 5 selection |
| `wp_presentation` | frame timing | 1 feedback | 0 clock_id; feedback: 1 presented, 2 discarded |

### Rules that matter
- **Mapping** ([xdg-shell](https://wayland.app/protocols/xdg-shell)): create toplevel, commit *without* a buffer, wait for `configure`, `ack_configure`, then the first buffer. When maximized, the configured size is mandatory; `suspended` (v6) means stop drawing.
- **Scale** ([fractional-scale](https://wayland.app/protocols/fractional-scale-v1)): `preferred_scale` / 120. Buffer = logical size × scale, rounded half away from zero; buffer scale stays 1; `set_destination(logical size)`. Without the protocol, use `preferred_buffer_scale` or output scale.
- **Vulkan** ([WSI chapter](https://docs.vulkan.org/spec/latest/chapters/VK_KHR_surface/wsi.html)): `currentExtent` is 0xFFFFFFFF, so we choose the size. `vkQueuePresentKHR` does the `wl_surface.commit`, so send `ack_configure`, geometry, and viewport requests *before* it. MAILBOX is always offered.
- **Frame pacing**: request `wl_surface.frame` before presenting; draw next only after its `done`. Hidden windows get no callback. FIFO presentation can therefore block forever on a hidden window: use MAILBOX plus frame callbacks, so nothing blocks the loop. The loop is one `poll()` over the display fd, an `eventfd` for wake-ups, and a `timerfd`; it sleeps when idle.
- **Text input** ([v3](https://wayland.app/protocols/text-input-unstable-v3)): collect events, apply on `done` in this order: remove preedit, delete surrounding, insert commit, set new preedit. Offsets are UTF-8 *bytes*; surrounding text is limited to 4000 bytes. Send state only when `done`'s serial equals the number of our `commit`s.
- **Cursor** ([cursor-shape](https://wayland.app/protocols/cursor-shape-v1)): default 1, pointer 4, text 9, col_resize 30, row_resize 31, edges 18–25. The serial must be from the last pointer `enter`. Fallback: load an Xcursor theme.
- **Keyboard**: `wl_keyboard.keymap` sends an XKB text keymap by fd. `dlopen("libxkbcommon.so.0")` ([docs](https://xkbcommon.org/doc/current/)): `xkb_context_new`, `xkb_keymap_new_from_string`, `xkb_state_new`, `xkb_state_update_mask`, `xkb_state_key_get_one_sym`, `xkb_state_key_get_utf8`, and `xkb_compose_*` for dead keys. Keycode = evdev code + 8. **Key repeat is our job** (`repeat_info`). Writing our own keymap parser is not worth it.
- **Clipboard** transfers go through pipes and must not block the loop; `set_selection` needs a recent input serial.

### Decorations
Mutter does not implement xdg-decoration, nor does Weston ([support table](https://wayland.app/protocols/xdg-decoration-unstable-v1)); its [start-up code](https://gitlab.gnome.org/GNOME/mutter/-/blob/main/src/wayland/meta-wayland.c) registers no such global. So on GNOME we draw everything: title bar, buttons, shadow, resize edges. Sanguine draws its own title bar on Windows too; use the same widget.
- Draw the shadow inside a larger surface; `set_window_geometry` = the visible window; `set_input_region` = window plus about 10 px of resize edge; drop shadow and rounding on tiled or maximized sides.
- Drag: `xdg_toplevel.move(seat, serial)`; edges: `resize` with top 1, bottom 2, left 4, right 8 (corners are sums); right click: `show_window_menu`. Hide buttons missing from `wm_capabilities`. Double-click to maximize is ours to do.
- KWin, Sway, and Hyprland support server decorations; follow the `configure` mode they answer with. Do not use libdecor: it brings GTK and its own look.

### Testing
- **WSLg** (Weston 9, WSLg 1.0.73 here) offers, listed **[run]**: `wl_compositor` 4, `wl_subcompositor`, `wl_shm`, `wl_seat` 7, `wl_data_device_manager` 3, `wl_output` 3, `xdg_wm_base` **1**, `wp_viewporter`, `wp_presentation`, relative pointer, pointer constraints, `zwp_text_input_manager_v1` (not v3). **Missing:** fractional scale, decoration, cursor shape, text-input v3, dmabuf, `axis_value120`, popup reposition. Good for testing the fallbacks and for a real window on this desktop.
- **Vulkan on WSLg works in software [run]:** Ubuntu 24.04 with Mesa 25.2 gives only `llvmpipe`. `vkCreateWaylandSurfaceKHR` succeeded and reported present support, at least 4 images, premultiplied alpha, MAILBOX and FIFO. No window was shown. So the renderer must request `max(minImageCount, n)` images.
- **Headless Weston** (not installed in the Ubuntu here; 13.0 is in apt; not run): `weston --backend=headless --renderer=pixman --width=1280 --height=800 --scale=2 --socket=sg-test --no-config --idle-time=0 --fake-seat --debug`, then `WAYLAND_DISPLAY=sg-test`. [Options](https://manpages.debian.org/unstable/weston/weston.1.en.html): `--refresh-rate` is in mHz; `--debug` allows output capture. `--fake-seat` is not on the manual page but is in the source; it sends no input.
- For input and newer protocols, headless Sway (`WLR_BACKENDS=headless`, virtual pointer and keyboard protocols, `grim` for screenshots) and `mutter --headless --virtual-monitor 1280x800` for GNOME behaviour. Known tools, not tried here.

## 8. macOS

No Mac was available: nothing here was run. Constants are from the [macOS 11.3 SDK headers](https://github.com/phracker/MacOSX-SDKs).

### Calling Objective-C from C
- `objc_getClass`, `sel_registerName`, `objc_msgSend` from `/usr/lib/libobjc.A.dylib`. **Cast `objc_msgSend` to the exact prototype at each call shape.** Never call it as variadic: on arm64 Apple passes variadic arguments on the stack, so they would be lost ([Apple](https://developer.apple.com/documentation/apple-silicon/addressing-architectural-differences-in-your-macos-code)). In Blood this means one typed function-pointer declaration per signature.
- Struct returns: `NSRect` (4 doubles) comes back in `d0–d3` on arm64 through ordinary `objc_msgSend`; on x86_64 it needs `objc_msgSend_stret` with a hidden pointer first. `NSPoint`, `NSSize`, `NSRange` come in registers on both. **Blood's FFI must support small structs by value in arguments and returns, in callbacks too** (`firstRectForCharacterRange:` returns an `NSRect`). Check this before starting; a tiny C or assembly shim is the fallback. Supporting only arm64 avoids `stret`.
- Wrap each loop pass in `objc_autoreleasePoolPush` / `Pop`. All AppKit calls on the main thread.

### Classes at run time
`objc_allocateClassPair(NSView, "SanguineView", 0)`, `class_addIvar` for one pointer to our state, `class_addMethod(cls, sel, imp, types)`, `class_addProtocol(objc_getProtocol("NSTextInputClient"))`, `objc_registerClassPair`. An implementation is a static C function `(id self, SEL _cmd, ...)`. Call super with `objc_msgSendSuper(&{self, superclass}, sel, ...)`. Add ivars before registering.

Type strings: `v@:` no arguments; `v@:@` one object; `c@:` returns BOOL (x86_64; `B@:` on arm64); NSRect `{CGRect={CGPoint=dd}{CGSize=dd}}`; NSRange `{_NSRange=QQ}`.

### Window and loop
- `[NSApplication sharedApplication]`, `setActivationPolicy: 0` (regular; needed without a bundle), `finishLaunching`. Window: `initWithContentRect:styleMask:backing:defer:` with titled 1 | closable 2 | miniaturizable 4 | resizable 8 | full-size content 0x8000; backing buffered 2. Custom title bar: `titlebarAppearsTransparent = YES`, `titleVisibility = 1` (hidden); the system still draws the traffic lights.
- Loop: `nextEventMatchingMask:NSUIntegerMax untilDate:distantFuture inMode:NSDefaultRunLoopMode dequeue:YES` and `sendEvent:`; it sleeps when idle. Wake: `CFRunLoopSourceSignal` + `CFRunLoopWakeUp`, or post an event of type 15 (application defined). **Live resize and menus run a nested loop** in another run loop mode, so frame sources must be added to `NSRunLoopCommonModes`.
- Scrolling: `scrollingDeltaX/Y` with `hasPreciseScrollingDeltas`, `phase`, and `momentumPhase`; the system supplies inertia. Pinch: `magnifyWithEvent:`.
- Scale: `backingScaleFactor`; handle `viewDidChangeBackingProperties`. Cursor: `NSCursor` in `resetCursorRects` or `cursorUpdate:`.

### Metal layer and frame pacing
- View: `wantsLayer = YES`, override `makeBackingLayer` to return a `CAMetalLayer`; set `device`, `pixelFormat` (BGRA8 = 80), `contentsScale`, `drawableSize` in pixels, [`maximumDrawableCount`](https://developer.apple.com/documentation/quartzcore/cametallayer/maximumdrawablecount) 2 or 3.
- [`CAMetalDisplayLink`](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink) (macOS 14+): `initWithMetalLayer:`, delegate method `metalDisplayLink:needsUpdate:`, whose update carries the drawable and target timestamps; `preferredFrameLatency` is [1 or 2](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/preferredframelatency). Use plain `present`; timed variants assert. Set `paused = YES` when nothing changes: that is the idle state. Older systems: `CVDisplayLink`, or require macOS 14.
- **Smooth resize** ([`presentsWithTransaction`](https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction), [Hume's measurements](https://thume.ca/2019/06/19/glitchless-metal-window-resizing/)): while resizing, set it to YES; `layerContentsRedrawPolicy` = 2 (during view resize). In `displayLayer:` draw synchronously: set `drawableSize`, `nextDrawable`, encode, `commit`, `waitUntilScheduled`, `[drawable present]`; not `presentDrawable:`. `layerContentsPlacement` 11 (top left) hides a late frame. Hume notes reports of lower frame rates with it, so switch it off in `viewDidEndLiveResize` and pause the display link meanwhile.

### Text input and accessibility
- [`NSTextInputClient`](https://developer.apple.com/documentation/appkit/nstextinputclient): in `keyDown:` call `interpretKeyEvents:`. Required, 11 with `doCommandBySelector:`: `insertText:replacementRange:`, `setMarkedText:selectedRange:replacementRange:`, `unmarkText`, `selectedRange`, `markedRange`, `hasMarkedText`, `attributedSubstringForProposedRange:actualRange:`, `validAttributesForMarkedText`, `firstRectForCharacterRange:actualRange:` (screen coordinates, places the candidate window), `characterIndexForPoint:`. Ranges are UTF-16 units. `insertText:` may get an `NSString` or an `NSAttributedString`. After moving the caret: `[inputContext invalidateCharacterCoordinates]`.
- Accessibility: the view returns `accessibilityChildren`, `accessibilityHitTest:`, and `accessibilityFocusedUIElement`. Each element is an [`NSAccessibilityElement`](https://developer.apple.com/documentation/appkit/nsaccessibilityelement-swift.class) subclass with role, label, `setAccessibilityFrameInParentSpace:`, parent, and `accessibilityPerformPress`. Changes: `NSAccessibilityPostNotification`. Build it on the first query, as on Windows.

## 9. What this means for the design

1. One text-input interface for all three: text by range, caret rectangle, preedit with styles, commit, delete around. Offsets differ (UTF-16 on Windows and macOS, UTF-8 on Wayland), so convert at the edge.
2. One accessibility tree, created on first request; UIA and NSAccessibility are thin views of it. (Linux needs AT-SPI over D-Bus; not researched here.)
3. One frame rule: "frame wanted" flag → platform signal → draw → present. Signals: swapchain waitable, `wl_surface.frame`, `CAMetalDisplayLink`. No flag, no wake-up.
4. The platform may call us to draw *now*, inside a resize. The frame function must be callable from a window callback, not only from our loop.
5. Our own title bar everywhere, with hit-test areas (drag, minimize, maximize, close, resize) reported to the platform layer.
6. Generate, do not type: slots, IIDs, and offsets from the compiler dump, Wayland tables from XML. Add a size and offset test for each struct.
