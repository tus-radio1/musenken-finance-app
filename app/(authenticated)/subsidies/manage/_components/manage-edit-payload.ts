export type LegacyEditFields = {
  approved_amount: number;
  actual_amount: number;
  receipt_date: string | null;
  receipt_url: string | null | undefined;
};

export function legacyEditFields(isLinked: boolean, fields: LegacyEditFields): Partial<LegacyEditFields> {
  return isLinked ? {} : fields;
}
