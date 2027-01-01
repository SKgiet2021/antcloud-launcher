package main

// How UI Automation's objects are laid out in memory. Windows is called by
// position here, so one wrong number is a crash on the PC: uia_table_test.go
// holds the whole tables and checks every number of this file on any computer.
//
// Counted from uiautomationclient.h of mingw-w64 and compared, position by
// position, with Microsoft's own metadata (windows-rs) on 25 December 2026.

type pcGUID struct {
	Data1        uint32
	Data2, Data3 uint16
	Data4        [8]byte
}

var (
	uiaClsid8 = pcGUID{0xe22ad333, 0xb25f, 0x460c, [8]byte{0x83, 0xd0, 0x05, 0x81, 0x10, 0x73, 0x95, 0xc9}} // CUIAutomation8
	uiaIid2   = pcGUID{0x34723aff, 0x0c9d, 0x49d0, [8]byte{0x98, 0x96, 0x7a, 0xb5, 0x2d, 0xf8, 0xcd, 0x8a}} // IUIAutomation2
	uiaClsid  = pcGUID{0xff48dba4, 0x60ef, 0x4201, [8]byte{0xaa, 0x87, 0x54, 0x10, 0x3e, 0xef, 0x59, 0x4e}} // CUIAutomation
	uiaIid    = pcGUID{0x30cbe57d, 0xd9d0, 0x452a, [8]byte{0xab, 0x13, 0x7a, 0xc5, 0xac, 0x48, 0x25, 0xee}} // IUIAutomation

	// Control pattern objects, asked for by GetCurrentPatternAs.
	uiaIidInvokePattern         = pcGUID{0xfb377fbe, 0x8ea6, 0x46d5, [8]byte{0x9c, 0x73, 0x64, 0x99, 0x64, 0x2d, 0x30, 0x59}}
	uiaIidValuePattern          = pcGUID{0xa94cd8b1, 0x0844, 0x4cd6, [8]byte{0x9d, 0x2d, 0x64, 0x05, 0x37, 0xab, 0x39, 0xe9}}
	uiaIidExpandCollapsePattern = pcGUID{0x619be086, 0x1f4e, 0x4ee4, [8]byte{0xba, 0xfa, 0x21, 0x01, 0x28, 0x73, 0x87, 0x30}}
	uiaIidSelectionPattern      = pcGUID{0x5ed5202e, 0xb2ac, 0x47a6, [8]byte{0xb6, 0x38, 0x4b, 0x0b, 0xf1, 0x40, 0xd7, 0x8e}}
	uiaIidSelectionItemPattern  = pcGUID{0xa8efa66a, 0x0fda, 0x421a, [8]byte{0x91, 0x94, 0x38, 0x02, 0x1f, 0x35, 0x78, 0xea}}
	uiaIidTogglePattern         = pcGUID{0x94cf8058, 0x9b8d, 0x4ab9, [8]byte{0x8b, 0xfd, 0x4c, 0xd0, 0xa3, 0x3c, 0x8c, 0x70}}
	uiaIidScrollItemPattern     = pcGUID{0xb488300f, 0xd015, 0x4f19, [8]byte{0x9c, 0x29, 0xbb, 0x59, 0x5e, 0x36, 0x45, 0xef}}
	uiaIidItemContainerPattern  = pcGUID{0xc690fdb2, 0x27a8, 0x423c, [8]byte{0x81, 0x2d, 0x42, 0x97, 0x73, 0xc9, 0x08, 0x4e}}
)

// Positions in the function tables, counted from QueryInterface at 0. The
// whole tables are in uia_table_test.go.
const (
	comRelease = 2

	uiaElementFromHandle       = 6
	uiaGetControlViewCondition = 18
	uiaCreateCacheRequest      = 20
	uiaCreatePropertyCondition = 23
	uiaCreateOrFromNativeArray = 30
	uia2PutConnectionTimeout   = 61
	uia2PutTransactionTimeout  = 63

	cacheAddProperty    = 3
	cachePutTreeScope   = 7
	cachePutTreeFilter  = 9
	cachePutElementMode = 11

	elemSetFocus             = 3
	elemFindAllBuildCache    = 8
	elemGetCachedProperty    = 12
	elemGetCurrentPatternAs  = 14
	elemGetCurrentName       = 23
	elemGetCurrentIsPassword = 35
	elemGetCachedControl     = 53
	elemGetCachedName        = 55
	elemGetCachedIsEnabled   = 60
	elemGetCachedIsPassword  = 67
	elemGetCachedIsOffscreen = 70
	elemGetCachedRect        = 75
	elemGetCachedLabeledBy   = 76

	arrGetLength  = 3
	arrGetElement = 4

	// IUIAutomationValuePattern
	valueSetValue      = 3
	valueGetValue      = 4
	valueGetIsReadOnly = 5

	// IUIAutomationInvokePattern
	invokeInvoke = 3

	// IUIAutomationExpandCollapsePattern
	expandExpand   = 3
	expandCollapse = 4
	expandGetState = 5

	// IUIAutomationSelectionPattern
	selectionGetSelection = 3

	// IUIAutomationSelectionItemPattern
	selectionItemSelect        = 3
	selectionItemGetIsSelected = 6

	// IUIAutomationTogglePattern
	toggleToggle   = 3
	toggleGetState = 4

	// IUIAutomationScrollItemPattern
	scrollItemScrollIntoView = 3

	// IUIAutomationItemContainerPattern
	itemContainerFindItem = 3
)

const (
	uiaPropBoundingRectangle = 30001
	uiaPropControlType       = 30003
	uiaPropName              = 30005
	uiaPropIsEnabled         = 30010
	uiaPropAutomationId      = 30011 // UIA_AutomationIdPropertyId
	uiaPropHelpText          = 30013 // UIA_HelpTextPropertyId
	uiaPropLabeledBy         = 30018 // UIA_LabeledByPropertyId
	uiaPropIsPassword        = 30019
	uiaPropIsOffscreen       = 30022
	uiaPropIsSelectAvailable = 30036
	uiaPropIsToggleAvailable = 30041
	uiaPropIsValueAvailable  = 30043
	uiaPropValueValue        = 30045
	uiaPropValueIsReadOnly   = 30046
	uiaPropSelectionSelected = 30079
	uiaPropToggleState       = 30086
	uiaPropLegacyName        = 30092 // UIA_LegacyIAccessibleNamePropertyId
	uiaPropLegacyDescription = 30094 // UIA_LegacyIAccessibleDescriptionPropertyId
	uiaPropLegacyHelp        = 30097 // UIA_LegacyIAccessibleHelpPropertyId
	uiaPropFullDescription   = 30159 // UIA_FullDescriptionPropertyId

	uiaPatternInvoke         = 10000
	uiaPatternSelection      = 10001
	uiaPatternValue          = 10002
	uiaPatternExpandCollapse = 10005
	uiaPatternSelectionItem  = 10010
	uiaPatternToggle         = 10015
	uiaPatternScrollItem     = 10017
	uiaPatternItemContainer  = 10019

	uiaTreeScopeElement     = 1
	uiaTreeScopeDescendants = 4
	uiaElementModeNone      = 0 // only what was asked for, no line back to the program
	uiaToggleOff            = 0
	uiaToggleOn             = 1
	uiaToggleMixed          = 2
	uiaExpandCollapsed      = 0
	uiaExpandExpanded       = 1
	uiaExpandPartially      = 2
	uiaExpandLeaf           = 3

	uiaTimeout = 0x80131505 // UIA_E_TIMEOUT
	rpcTimeout = 0x8001011f // RPC_E_TIMEOUT

	// How long UI Automation waits for a program: for its window, and for one
	// answer about it. Windows' own limits are 2 and 20 seconds.
	uiaConnectionMs  = 700
	uiaTransactionMs = 1200

	// No more than this many controls are looked at in one read.
	uiaMostControls = 5000
	uiaMostWindows  = 8
	uiaMostName     = 400   // UTF-16 units taken from a name; the answer keeps 80 letters
	uiaMostValue    = 40000 // UTF-16 units read from a field, kept in memory only
)

const (
	variantInt  = 3  // VT_I4
	variantBSTR = 8  // VT_BSTR
	variantBool = 11 // VT_BOOL, 16 bits, true is -1
)

// pcVariant is a VARIANT on 64-bit Windows: 24 bytes, the value at 8.
type pcVariant struct {
	vt         uint16
	r1, r2, r3 uint16
	lo, hi     uint64
}

// pcRect is a RECT: four 32-bit numbers.
type pcRect struct{ left, top, right, bottom int32 }
