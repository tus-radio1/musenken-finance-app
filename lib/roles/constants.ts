export const ROLE_TYPES = {
  ADMIN: "admin",
  ACCOUNTING: "accounting",
  LEADER: "leader",
  GENERAL: "general",
} as const;

export type KnownRoleType = (typeof ROLE_TYPES)[keyof typeof ROLE_TYPES];
export type RoleType = KnownRoleType | (string & {});

export const ROLE_NAMES_JA = {
  ACCOUNTING: "会計",
  CHAIR: "部長",
  VICE_CHAIR: "副部長",
  PROVISIONAL_MEMBER: "仮部員",
  OB: "OB",
  OG: "OG",
  ALUMNI: "OB・OG",
} as const;

/** Tier 7 names override all other assigned roles, regardless of role type. */
export const TIER7_ROLE_NAMES = [
  ROLE_NAMES_JA.PROVISIONAL_MEMBER,
  ROLE_NAMES_JA.OB,
  ROLE_NAMES_JA.OG,
  ROLE_NAMES_JA.ALUMNI,
] as const;

export type KnownRoleNameJa =
  (typeof ROLE_NAMES_JA)[keyof typeof ROLE_NAMES_JA];
export type RoleNameJa = KnownRoleNameJa | (string & {});

export const MANAGE_MEMBER_ROLE_NAMES = [
  ROLE_NAMES_JA.ACCOUNTING,
  ROLE_NAMES_JA.CHAIR,
  ROLE_NAMES_JA.VICE_CHAIR,
] as const;

/** accounting_groups.type values used by the permission rules. */
export const GROUP_TYPES = {
  GENERAL: "general",
  TEAM: "team",
  CLUB: "club",
} as const;

/**
 * Group types a user may pick when creating an accounting group. `club` is
 * excluded on purpose: the single club-wide group is seeded, not user-created.
 */
export const SELECTABLE_GROUP_TYPES = [
  {
    value: GROUP_TYPES.GENERAL,
    label: "公開",
    description: "部員全員が閲覧・申請できます",
  },
  {
    value: GROUP_TYPES.TEAM,
    label: "班メンバー限定",
    description:
      "この班に紐づく役職の部員と、部長・副部長・会計だけが閲覧・申請できます",
  },
] as const;

export const DEFAULT_GROUP_TYPE = GROUP_TYPES.GENERAL;
