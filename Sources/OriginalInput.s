// The shared entry instructions are validated by the iOS layout fingerprints
// before the test app is signed.
.text
.p2align 2

.globl _GPMOriginalInputUpdate
.private_extern _GPMOriginalInputUpdate
_GPMOriginalInputUpdate:
    .long 0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd
    adrp x16, _gpmInputContinuation@PAGE
    ldr x16, [x16, _gpmInputContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalControllerLayout
.private_extern _GPMOriginalControllerLayout
_GPMOriginalControllerLayout:
    .long 0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd
    adrp x16, _gpmControllerContinuation@PAGE
    ldr x16, [x16, _gpmControllerContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalControlRefresh
.private_extern _GPMOriginalControlRefresh
_GPMOriginalControlRefresh:
    .long 0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4
    adrp x16, _gpmControlRefreshContinuation@PAGE
    ldr x16, [x16, _gpmControlRefreshContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalControlSelection
.private_extern _GPMOriginalControlSelection
_GPMOriginalControlSelection:
    .long 0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0103f3
    adrp x16, _gpmControlSelectionContinuation@PAGE
    ldr x16, [x16, _gpmControlSelectionContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalDropdownShow
.private_extern _GPMOriginalDropdownShow
_GPMOriginalDropdownShow:
    .long 0xd10143ff, 0x6d0123e9, 0xa90257f6, 0xa9034ff4
    adrp x16, _gpmDropdownShowContinuation@PAGE
    ldr x16, [x16, _gpmDropdownShowContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalCameraTargets
.private_extern _GPMOriginalCameraTargets
_GPMOriginalCameraTargets:
    .long 0xd10343ff, 0x6d0823e9, 0xa9095ff8, 0xa90a57f6
    adrp x16, _gpmCameraTargetsContinuation@PAGE
    ldr x16, [x16, _gpmCameraTargetsContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalPostProcess
.private_extern _GPMOriginalPostProcess
_GPMOriginalPostProcess:
    .long 0xd10703ff, 0xa9176ffc, 0xa9185ff8, 0xa91957f6
    adrp x16, _gpmPostProcessContinuation@PAGE
    ldr x16, [x16, _gpmPostProcessContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalCursorTexture
.private_extern _GPMOriginalCursorTexture
_GPMOriginalCursorTexture:
    .long 0xd10103ff, 0x6d0123e9, 0xa9024ff4, 0xa9037bfd
    adrp x16, _gpmCursorTextureContinuation@PAGE
    ldr x16, [x16, _gpmCursorTextureContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalShortcutWheel
.private_extern _GPMOriginalShortcutWheel
_GPMOriginalShortcutWheel:
    .long 0xd10103ff, 0x6d0123e9, 0xa9024ff4, 0xa9037bfd
    adrp x16, _gpmShortcutWheelContinuation@PAGE
    ldr x16, [x16, _gpmShortcutWheelContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalMapGestureUpdate
.private_extern _GPMOriginalMapGestureUpdate
_GPMOriginalMapGestureUpdate:
    .long 0xd10143ff, 0xa90257f6, 0xa9034ff4, 0xa9047bfd
    adrp x16, _gpmMapGestureContinuation@PAGE
    ldr x16, [x16, _gpmMapGestureContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalTouchImage
.private_extern _GPMOriginalTouchImage
_GPMOriginalTouchImage:
    .long 0xd101c3ff, 0xa9054ff4, 0xa9067bfd, 0x910183fd
    adrp x16, _gpmTouchImageContinuation@PAGE
    ldr x16, [x16, _gpmTouchImageContinuation@PAGEOFF]
    br x16

.globl _GPMOriginalUIDCanvas
.private_extern _GPMOriginalUIDCanvas
_GPMOriginalUIDCanvas:
    // Load the same managed static field as the selected game's original entry.
    adrp x16, _gpmUIDCanvasStatics@PAGE
    ldr x8, [x16, _gpmUIDCanvasStatics@PAGEOFF]
    ldr x8, [x8]
    adrp x16, _gpmUIDCanvasMemberOffset@PAGE
    ldr x16, [x16, _gpmUIDCanvasMemberOffset@PAGEOFF]
    ldr x8, [x8, x16]
    adrp x16, _gpmUIDCanvasContinuation@PAGE
    ldr x16, [x16, _gpmUIDCanvasContinuation@PAGEOFF]
    br x16

.subsections_via_symbols
