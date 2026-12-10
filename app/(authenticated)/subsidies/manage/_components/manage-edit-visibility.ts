export function manageEditFieldVisibility(isLinked: boolean) {
  return {
    showReceiptDate: !isLinked,
    showActualAmount: !isLinked,
    showReceiptUpload: !isLinked,
    calculatedAmountReadOnly: isLinked,
  };
}
