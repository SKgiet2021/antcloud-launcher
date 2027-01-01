package main

import (
	"fmt"
	"strings"
	"testing"
	"unsafe"
)

// The function tables, in the order of uiautomationclient.h (mingw-w64), each
// with what it inherits. A function's position is its place in the list, from 0.

// IUIAutomation2. The first 58 are IUIAutomation, of which the first 3 are IUnknown.
var uiaTable = strings.Fields(`
	QueryInterface AddRef Release CompareElements CompareRuntimeIds GetRootElement
	ElementFromHandle ElementFromPoint GetFocusedElement GetRootElementBuildCache
	ElementFromHandleBuildCache ElementFromPointBuildCache GetFocusedElementBuildCache
	CreateTreeWalker get_ControlViewWalker get_ContentViewWalker get_RawViewWalker
	get_RawViewCondition get_ControlViewCondition get_ContentViewCondition CreateCacheRequest
	CreateTrueCondition CreateFalseCondition CreatePropertyCondition CreatePropertyConditionEx
	CreateAndCondition CreateAndConditionFromArray CreateAndConditionFromNativeArray
	CreateOrCondition CreateOrConditionFromArray CreateOrConditionFromNativeArray
	CreateNotCondition AddAutomationEventHandler RemoveAutomationEventHandler
	AddPropertyChangedEventHandlerNativeArray AddPropertyChangedEventHandler
	RemovePropertyChangedEventHandler AddStructureChangedEventHandler
	RemoveStructureChangedEventHandler AddFocusChangedEventHandler
	RemoveFocusChangedEventHandler RemoveAllEventHandlers IntNativeArrayToSafeArray
	IntSafeArrayToNativeArray RectToVariant VariantToRect SafeArrayToRectNativeArray
	CreateProxyFactoryEntry get_ProxyFactoryMapping GetPropertyProgrammaticName
	GetPatternProgrammaticName PollForPotentialSupportedPatterns
	PollForPotentialSupportedProperties CheckNotSupported get_ReservedNotSupportedValue
	get_ReservedMixedAttributeValue ElementFromIAccessible ElementFromIAccessibleBuildCache
	get_AutoSetFocus put_AutoSetFocus get_ConnectionTimeout put_ConnectionTimeout
	get_TransactionTimeout put_TransactionTimeout`)

// IUIAutomationCacheRequest
var uiaCacheTable = strings.Fields(`
	QueryInterface AddRef Release AddProperty AddPattern Clone get_TreeScope put_TreeScope
	get_TreeFilter put_TreeFilter get_AutomationElementMode put_AutomationElementMode`)

// IUIAutomationElement
var uiaElementTable = strings.Fields(`
	QueryInterface AddRef Release SetFocus GetRuntimeId FindFirst FindAll FindFirstBuildCache
	FindAllBuildCache BuildUpdatedCache GetCurrentPropertyValue GetCurrentPropertyValueEx
	GetCachedPropertyValue GetCachedPropertyValueEx GetCurrentPatternAs GetCachedPatternAs
	GetCurrentPattern GetCachedPattern GetCachedParent GetCachedChildren get_CurrentProcessId
	get_CurrentControlType get_CurrentLocalizedControlType get_CurrentName
	get_CurrentAcceleratorKey get_CurrentAccessKey get_CurrentHasKeyboardFocus
	get_CurrentIsKeyboardFocusable get_CurrentIsEnabled get_CurrentAutomationId
	get_CurrentClassName get_CurrentHelpText get_CurrentCulture get_CurrentIsControlElement
	get_CurrentIsContentElement get_CurrentIsPassword get_CurrentNativeWindowHandle
	get_CurrentItemType get_CurrentIsOffscreen get_CurrentOrientation get_CurrentFrameworkId
	get_CurrentIsRequiredForForm get_CurrentItemStatus get_CurrentBoundingRectangle
	get_CurrentLabeledBy get_CurrentAriaRole get_CurrentAriaProperties
	get_CurrentIsDataValidForForm get_CurrentControllerFor get_CurrentDescribedBy
	get_CurrentFlowsTo get_CurrentProviderDescription get_CachedProcessId get_CachedControlType
	get_CachedLocalizedControlType get_CachedName get_CachedAcceleratorKey get_CachedAccessKey
	get_CachedHasKeyboardFocus get_CachedIsKeyboardFocusable get_CachedIsEnabled
	get_CachedAutomationId get_CachedClassName get_CachedHelpText get_CachedCulture
	get_CachedIsControlElement get_CachedIsContentElement get_CachedIsPassword
	get_CachedNativeWindowHandle get_CachedItemType get_CachedIsOffscreen get_CachedOrientation
	get_CachedFrameworkId get_CachedIsRequiredForForm get_CachedItemStatus
	get_CachedBoundingRectangle get_CachedLabeledBy get_CachedAriaRole get_CachedAriaProperties
	get_CachedIsDataValidForForm get_CachedControllerFor get_CachedDescribedBy get_CachedFlowsTo
	get_CachedProviderDescription GetClickablePoint`)

// IUIAutomationElementArray
var uiaArrayTable = strings.Fields(`
	QueryInterface AddRef Release get_Length GetElement`)

// IUIAutomationValuePattern
var uiaValueTable = strings.Fields(`
	QueryInterface AddRef Release SetValue get_CurrentValue get_CurrentIsReadOnly
	get_CachedValue get_CachedIsReadOnly`)

// IUIAutomationInvokePattern
var uiaInvokeTable = strings.Fields(`QueryInterface AddRef Release Invoke`)

// IUIAutomationExpandCollapsePattern
var uiaExpandCollapseTable = strings.Fields(`
	QueryInterface AddRef Release Expand Collapse
	get_CurrentExpandCollapseState get_CachedExpandCollapseState`)

// IUIAutomationSelectionPattern
var uiaSelectionTable = strings.Fields(`
	QueryInterface AddRef Release GetCurrentSelection get_CurrentCanSelectMultiple
	get_CurrentIsSelectionRequired GetCachedSelection get_CachedCanSelectMultiple
	get_CachedIsSelectionRequired`)

// IUIAutomationSelectionItemPattern
var uiaSelectionItemTable = strings.Fields(`
	QueryInterface AddRef Release Select AddToSelection RemoveFromSelection
	get_CurrentIsSelected get_CurrentSelectionContainer get_CachedIsSelected
	get_CachedSelectionContainer`)

// IUIAutomationTogglePattern
var uiaToggleTable = strings.Fields(`
	QueryInterface AddRef Release Toggle get_CurrentToggleState get_CachedToggleState`)

// IUIAutomationScrollItemPattern
var uiaScrollItemTable = strings.Fields(`QueryInterface AddRef Release ScrollIntoView`)

// IUIAutomationItemContainerPattern
var uiaItemContainerTable = strings.Fields(`QueryInterface AddRef Release FindItemByProperty`)

func TestUIAFunctionPositions(t *testing.T) {
	if len(uiaTable) != 64 || len(uiaCacheTable) != 12 || len(uiaElementTable) != 85 || len(uiaArrayTable) != 5 {
		t.Fatal("a table is not complete:", len(uiaTable), len(uiaCacheTable), len(uiaElementTable), len(uiaArrayTable))
	}
	for name, n := range map[string]int{"value": 8, "invoke": 4, "expand": 7, "selection": 9,
		"selection item": 10, "toggle": 6, "scroll item": 4, "item container": 4} {
		table := map[string][]string{"value": uiaValueTable, "invoke": uiaInvokeTable, "expand": uiaExpandCollapseTable,
			"selection": uiaSelectionTable, "selection item": uiaSelectionItemTable, "toggle": uiaToggleTable,
			"scroll item": uiaScrollItemTable, "item container": uiaItemContainerTable}[name]
		if len(table) != n {
			t.Fatal(name, "table is not complete:", len(table))
		}
	}
	if uiaTable[57] != "ElementFromIAccessibleBuildCache" || uiaTable[58] != "get_AutoSetFocus" {
		t.Fatal("IUIAutomation2 must start at 58")
	}
	for _, table := range [][]string{uiaTable, uiaCacheTable, uiaElementTable, uiaArrayTable,
		uiaValueTable, uiaInvokeTable, uiaExpandCollapseTable, uiaSelectionTable,
		uiaSelectionItemTable, uiaToggleTable, uiaScrollItemTable, uiaItemContainerTable} {
		if table[0] != "QueryInterface" || table[1] != "AddRef" || table[comRelease] != "Release" {
			t.Fatal("IUnknown comes first:", table[:3])
		}
	}
	for _, c := range []struct {
		table []string
		slot  int
		name  string
	}{
		{uiaTable, uiaElementFromHandle, "ElementFromHandle"},
		{uiaTable, uiaGetControlViewCondition, "get_ControlViewCondition"},
		{uiaTable, uiaCreateCacheRequest, "CreateCacheRequest"},
		{uiaTable, uiaCreatePropertyCondition, "CreatePropertyCondition"},
		{uiaTable, uiaCreateOrFromNativeArray, "CreateOrConditionFromNativeArray"},
		{uiaTable, uia2PutConnectionTimeout, "put_ConnectionTimeout"},
		{uiaTable, uia2PutTransactionTimeout, "put_TransactionTimeout"},
		{uiaCacheTable, cacheAddProperty, "AddProperty"},
		{uiaCacheTable, cachePutTreeScope, "put_TreeScope"},
		{uiaCacheTable, cachePutTreeFilter, "put_TreeFilter"},
		{uiaCacheTable, cachePutElementMode, "put_AutomationElementMode"},
		{uiaElementTable, elemSetFocus, "SetFocus"},
		{uiaElementTable, elemFindAllBuildCache, "FindAllBuildCache"},
		{uiaElementTable, elemGetCachedProperty, "GetCachedPropertyValue"},
		{uiaElementTable, elemGetCurrentPatternAs, "GetCurrentPatternAs"},
		{uiaElementTable, elemGetCurrentName, "get_CurrentName"},
		{uiaElementTable, elemGetCurrentIsPassword, "get_CurrentIsPassword"},
		{uiaElementTable, elemGetCachedControl, "get_CachedControlType"},
		{uiaElementTable, elemGetCachedName, "get_CachedName"},
		{uiaElementTable, elemGetCachedIsEnabled, "get_CachedIsEnabled"},
		{uiaElementTable, elemGetCachedIsPassword, "get_CachedIsPassword"},
		{uiaElementTable, elemGetCachedIsOffscreen, "get_CachedIsOffscreen"},
		{uiaElementTable, elemGetCachedRect, "get_CachedBoundingRectangle"},
		{uiaElementTable, elemGetCachedLabeledBy, "get_CachedLabeledBy"},
		{uiaArrayTable, arrGetLength, "get_Length"},
		{uiaArrayTable, arrGetElement, "GetElement"},
		{uiaValueTable, valueSetValue, "SetValue"},
		{uiaValueTable, valueGetValue, "get_CurrentValue"},
		{uiaValueTable, valueGetIsReadOnly, "get_CurrentIsReadOnly"},
		{uiaInvokeTable, invokeInvoke, "Invoke"},
		{uiaExpandCollapseTable, expandExpand, "Expand"},
		{uiaExpandCollapseTable, expandCollapse, "Collapse"},
		{uiaExpandCollapseTable, expandGetState, "get_CurrentExpandCollapseState"},
		{uiaSelectionTable, selectionGetSelection, "GetCurrentSelection"},
		{uiaSelectionItemTable, selectionItemSelect, "Select"},
		{uiaSelectionItemTable, selectionItemGetIsSelected, "get_CurrentIsSelected"},
		{uiaToggleTable, toggleToggle, "Toggle"},
		{uiaToggleTable, toggleGetState, "get_CurrentToggleState"},
		{uiaScrollItemTable, scrollItemScrollIntoView, "ScrollIntoView"},
		{uiaItemContainerTable, itemContainerFindItem, "FindItemByProperty"},
	} {
		if c.table[c.slot] != c.name {
			t.Errorf("position %d is %s, not %s", c.slot, c.table[c.slot], c.name)
		}
	}
}

func (g pcGUID) String() string {
	return fmt.Sprintf("%08x-%04x-%04x-%x-%x", g.Data1, g.Data2, g.Data3, g.Data4[:2], g.Data4[2:])
}

func TestUIANumbers(t *testing.T) {
	for got, want := range map[pcGUID]string{
		uiaClsid:  "ff48dba4-60ef-4201-aa87-54103eef594e",
		uiaIid:    "30cbe57d-d9d0-452a-ab13-7ac5ac4825ee",
		uiaClsid8: "e22ad333-b25f-460c-83d0-0581107395c9",
		uiaIid2:   "34723aff-0c9d-49d0-9896-7ab52df8cd8a",

		uiaIidInvokePattern:         "fb377fbe-8ea6-46d5-9c73-6499642d3059",
		uiaIidValuePattern:          "a94cd8b1-0844-4cd6-9d2d-640537ab39e9",
		uiaIidExpandCollapsePattern: "619be086-1f4e-4ee4-bafa-210128738730",
		uiaIidSelectionPattern:      "5ed5202e-b2ac-47a6-b638-4b0bf140d78e",
		uiaIidSelectionItemPattern:  "a8efa66a-0fda-421a-9194-38021f3578ea",
		uiaIidTogglePattern:         "94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70",
		uiaIidScrollItemPattern:     "b488300f-d015-4f19-9c29-bb595e3645ef",
		uiaIidItemContainerPattern:  "c690fdb2-27a8-423c-812d-429773c9084e",
	} {
		if got.String() != want {
			t.Errorf("%v, want %s", got, want)
		}
	}
	for _, c := range []struct {
		name      string
		got, want int
	}{
		{"UIA_BoundingRectanglePropertyId", uiaPropBoundingRectangle, 30001},
		{"UIA_ControlTypePropertyId", uiaPropControlType, 30003},
		{"UIA_NamePropertyId", uiaPropName, 30005},
		{"UIA_IsEnabledPropertyId", uiaPropIsEnabled, 30010},
		{"UIA_AutomationIdPropertyId", uiaPropAutomationId, 30011},
		{"UIA_HelpTextPropertyId", uiaPropHelpText, 30013},
		{"UIA_LabeledByPropertyId", uiaPropLabeledBy, 30018},
		{"UIA_IsPasswordPropertyId", uiaPropIsPassword, 30019},
		{"UIA_IsOffscreenPropertyId", uiaPropIsOffscreen, 30022},
		{"UIA_IsSelectionItemPatternAvailablePropertyId", uiaPropIsSelectAvailable, 30036},
		{"UIA_IsTogglePatternAvailablePropertyId", uiaPropIsToggleAvailable, 30041},
		{"UIA_IsValuePatternAvailablePropertyId", uiaPropIsValueAvailable, 30043},
		{"UIA_ValueValuePropertyId", uiaPropValueValue, 30045},
		{"UIA_ValueIsReadOnlyPropertyId", uiaPropValueIsReadOnly, 30046},
		{"UIA_SelectionItemIsSelectedPropertyId", uiaPropSelectionSelected, 30079},
		{"UIA_ToggleToggleStatePropertyId", uiaPropToggleState, 30086},
		{"UIA_LegacyIAccessibleNamePropertyId", uiaPropLegacyName, 30092},
		{"UIA_LegacyIAccessibleDescriptionPropertyId", uiaPropLegacyDescription, 30094},
		{"UIA_LegacyIAccessibleHelpPropertyId", uiaPropLegacyHelp, 30097},
		{"UIA_FullDescriptionPropertyId", uiaPropFullDescription, 30159},
		{"UIA_InvokePatternId", uiaPatternInvoke, 10000},
		{"UIA_SelectionPatternId", uiaPatternSelection, 10001},
		{"UIA_ValuePatternId", uiaPatternValue, 10002},
		{"UIA_ExpandCollapsePatternId", uiaPatternExpandCollapse, 10005},
		{"UIA_SelectionItemPatternId", uiaPatternSelectionItem, 10010},
		{"UIA_TogglePatternId", uiaPatternToggle, 10015},
		{"UIA_ScrollItemPatternId", uiaPatternScrollItem, 10017},
		{"UIA_ItemContainerPatternId", uiaPatternItemContainer, 10019},
		{"UIA_ButtonControlTypeId", uiaButton, 50000},
		{"UIA_CheckBoxControlTypeId", uiaCheckBox, 50002},
		{"UIA_ComboBoxControlTypeId", uiaComboBox, 50003},
		{"UIA_EditControlTypeId", uiaEdit, 50004},
		{"UIA_HyperlinkControlTypeId", uiaHyperlink, 50005},
		{"UIA_ListItemControlTypeId", uiaListItem, 50007},
		{"UIA_ListControlTypeId", uiaListControl, 50008},
		{"UIA_MenuItemControlTypeId", uiaMenuItem, 50011},
		{"UIA_RadioButtonControlTypeId", uiaRadioButton, 50013},
		{"UIA_SliderControlTypeId", uiaSlider, 50015},
		{"UIA_TabItemControlTypeId", uiaTabItem, 50019},
		{"UIA_TreeItemControlTypeId", uiaTreeItem, 50024},
		{"UIA_DocumentControlTypeId", uiaDocumentControl, 50030},
		{"UIA_DataItemControlTypeId", uiaDataItem, 50029},
		{"UIA_SplitButtonControlTypeId", uiaSplitButton, 50031},
		{"TreeScope_Element", uiaTreeScopeElement, 1},
		{"TreeScope_Descendants", uiaTreeScopeDescendants, 4},
		{"AutomationElementMode_None", uiaElementModeNone, 0},
		{"ToggleState_Off", uiaToggleOff, 0},
		{"ToggleState_On", uiaToggleOn, 1},
		{"ToggleState_Indeterminate", uiaToggleMixed, 2},
		{"ExpandCollapseState_Collapsed", uiaExpandCollapsed, 0},
		{"ExpandCollapseState_Expanded", uiaExpandExpanded, 1},
		{"ExpandCollapseState_PartiallyExpanded", uiaExpandPartially, 2},
		{"ExpandCollapseState_LeafNode", uiaExpandLeaf, 3},
		{"UIA_E_TIMEOUT", uiaTimeout, 0x80131505},
		{"VT_I4", variantInt, 3},
		{"VT_BSTR", variantBSTR, 8},
		{"VT_BOOL", variantBool, 11},
	} {
		if c.got != c.want {
			t.Errorf("%s is %d, want %d", c.name, c.got, c.want)
		}
	}
}

// VARIANT: a 16-bit type, three 16-bit reserved words, then a union of 16
// bytes (its largest member is two addresses). RECT: four 32-bit numbers.
func TestUIAMemoryLayout(t *testing.T) {
	var v pcVariant
	if unsafe.Sizeof(v) != 24 || unsafe.Offsetof(v.vt) != 0 || unsafe.Offsetof(v.lo) != 8 {
		t.Error("VARIANT", unsafe.Sizeof(v), unsafe.Offsetof(v.lo))
	}
	var r pcRect
	if unsafe.Sizeof(r) != 16 || unsafe.Offsetof(r.top) != 4 || unsafe.Offsetof(r.right) != 8 || unsafe.Offsetof(r.bottom) != 12 {
		t.Error("RECT", unsafe.Sizeof(r))
	}
	if unsafe.Sizeof(pcGUID{}) != 16 {
		t.Error("GUID", unsafe.Sizeof(pcGUID{}))
	}
}
