/** An uncertain purchase write must keep its dialog open until retry or discard. */
export function canClosePurchaseDraft(uncertainOutcome: boolean, explicitDiscard: boolean): boolean {
  return !uncertainOutcome || explicitDiscard;
}
