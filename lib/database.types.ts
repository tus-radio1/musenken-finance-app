
export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[]

export type Database = {
  
  "graphql_public": {
          Tables: {
            [_ in never]: never
          }
          Views: {
            [_ in never]: never
          }
          Functions: {
            "graphql":
{ Args: { "extensions"?: Json,"operationName"?: string,"query"?: string,"variables"?: Json }; Returns: Json
                           }
          }
          Enums: {
            [_ in never]: never
          }
          CompositeTypes: {
            [_ in never]: never
          }
        },"public": {
          Tables: {
            "accounting_groups": {
                  Row: {
                    "created_at": string | null,"id": string,"is_active": boolean,"name": string,"type": string | null,"updated_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string | null,"id"?: string,"is_active"?: boolean,"name": string,"type"?: string | null,"updated_at"?: string | null
                  }
                  Update: {
                    "created_at"?: string | null,"id"?: string,"is_active"?: boolean,"name"?: string,"type"?: string | null,"updated_at"?: string | null
                  }
                  Relationships: [
                    
                  ]
                },"audit_logs": {
                  Row: {
                    "action": string,"actor_kind": string,"actor_label": string | null,"changed_at": string,"changed_by": string | null,"id": string,"new_data": Json | null,"old_data": Json | null,"operation_id": string | null,"record_id": string,"source": string,"table_name": string
                  }
                  ComputedFields: never
                  Insert: {
                    "action": string,"actor_kind"?: string,"actor_label"?: string | null,"changed_at"?: string,"changed_by"?: string | null,"id"?: string,"new_data"?: Json | null,"old_data"?: Json | null,"operation_id"?: string | null,"record_id": string,"source"?: string,"table_name": string
                  }
                  Update: {
                    "action"?: string,"actor_kind"?: string,"actor_label"?: string | null,"changed_at"?: string,"changed_by"?: string | null,"id"?: string,"new_data"?: Json | null,"old_data"?: Json | null,"operation_id"?: string | null,"record_id"?: string,"source"?: string,"table_name"?: string
                  }
                  Relationships: [
                    
                  ]
                },"budgets": {
                  Row: {
                    "accounting_group_id": string,"amount": number,"carryover_amount": number,"created_at": string | null,"fiscal_year_id": number,"id": string,"updated_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "accounting_group_id": string,"amount"?: number,"carryover_amount"?: number,"created_at"?: string | null,"fiscal_year_id": number,"id"?: string,"updated_at"?: string | null
                  }
                  Update: {
                    "accounting_group_id"?: string,"amount"?: number,"carryover_amount"?: number,"created_at"?: string | null,"fiscal_year_id"?: number,"id"?: string,"updated_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "budgets_accounting_group_id_fkey"
      columns: ["accounting_group_id"]
isOneToOne: false
      referencedRelation: "accounting_groups"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "budgets_fiscal_year_id_fkey"
      columns: ["fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["year"]
    }
                  ]
                },"cash_counts": {
                  Row: {
                    "counted_on": string,"created_at": string,"created_by": string,"foreign_items": NonNullable<Json>,"id": string,"note": string | null,"updated_at": string,"updated_by": string | null,"yen_1": number,"yen_10": number,"yen_100": number,"yen_1000": number,"yen_10000": number,"yen_2000": number,"yen_5": number,"yen_50": number,"yen_500": number,"yen_5000": number
                  }
                  ComputedFields: never
                  Insert: {
                    "counted_on": string,"created_at"?: string,"created_by"?: string,"foreign_items"?: NonNullable<Json>,"id"?: string,"note"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"yen_1"?: number,"yen_10"?: number,"yen_100"?: number,"yen_1000"?: number,"yen_10000"?: number,"yen_2000"?: number,"yen_5"?: number,"yen_50"?: number,"yen_500"?: number,"yen_5000"?: number
                  }
                  Update: {
                    "counted_on"?: string,"created_at"?: string,"created_by"?: string,"foreign_items"?: NonNullable<Json>,"id"?: string,"note"?: string | null,"updated_at"?: string,"updated_by"?: string | null,"yen_1"?: number,"yen_10"?: number,"yen_100"?: number,"yen_1000"?: number,"yen_10000"?: number,"yen_2000"?: number,"yen_5"?: number,"yen_50"?: number,"yen_500"?: number,"yen_5000"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "cash_counts_created_by_fkey"
      columns: ["created_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "cash_counts_updated_by_fkey"
      columns: ["updated_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    }
                  ]
                },"financial_accounts": {
                  Row: {
                    "created_at": string,"display_order": number,"id": string,"is_active": boolean,"name": string,"type": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"display_order"?: number,"id"?: string,"is_active"?: boolean,"name": string,"type": string,"updated_at"?: string
                  }
                  Update: {
                    "created_at"?: string,"display_order"?: number,"id"?: string,"is_active"?: boolean,"name"?: string,"type"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    
                  ]
                },"fiscal_years": {
                  Row: {
                    "created_at": string | null,"end_date": string,"is_current": boolean | null,"start_date": string,"updated_at": string | null,"year": number
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string | null,"end_date": string,"is_current"?: boolean | null,"start_date": string,"updated_at"?: string | null,"year": number
                  }
                  Update: {
                    "created_at"?: string | null,"end_date"?: string,"is_current"?: boolean | null,"start_date"?: string,"updated_at"?: string | null,"year"?: number
                  }
                  Relationships: [
                    
                  ]
                },"profiles": {
                  Row: {
                    "created_at": string | null,"deleted_at": string | null,"grade": number | null,"id": string,"name": string,"student_number": string | null,"updated_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string | null,"deleted_at"?: string | null,"grade"?: number | null,"id": string,"name": string,"student_number"?: string | null,"updated_at"?: string | null
                  }
                  Update: {
                    "created_at"?: string | null,"deleted_at"?: string | null,"grade"?: number | null,"id"?: string,"name"?: string,"student_number"?: string | null,"updated_at"?: string | null
                  }
                  Relationships: [
                    
                  ]
                },"rate_limit_hits": {
                  Row: {
                    "bucket": string,"count": number,"key_hash": string,"reset_at": string,"window_start": string
                  }
                  ComputedFields: never
                  Insert: {
                    "bucket": string,"count": number,"key_hash": string,"reset_at": string,"window_start": string
                  }
                  Update: {
                    "bucket"?: string,"count"?: number,"key_hash"?: string,"reset_at"?: string,"window_start"?: string
                  }
                  Relationships: [
                    
                  ]
                },"receipt_cleanup_claims": {
                  Row: {
                    "claimed_at": string,"owner_id": string,"path": string
                  }
                  ComputedFields: never
                  Insert: {
                    "claimed_at"?: string,"owner_id": string,"path": string
                  }
                  Update: {
                    "claimed_at"?: string,"owner_id"?: string,"path"?: string
                  }
                  Relationships: [
                    
                  ]
                },"receipt_upload_intents": {
                  Row: {
                    "created_at": string,"deleted_at": string | null,"expected_mime": string,"expected_size": number,"expires_at": string,"owner_id": string,"path": string,"verified_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string,"deleted_at"?: string | null,"expected_mime": string,"expected_size": number,"expires_at": string,"owner_id": string,"path": string,"verified_at"?: string | null
                  }
                  Update: {
                    "created_at"?: string,"deleted_at"?: string | null,"expected_mime"?: string,"expected_size"?: number,"expires_at"?: string,"owner_id"?: string,"path"?: string,"verified_at"?: string | null
                  }
                  Relationships: [
                    
                  ]
                },"roles": {
                  Row: {
                    "accounting_group_id": string | null,"created_at": string | null,"id": string,"name": string,"type": string,"updated_at": string | null
                  }
                  ComputedFields: never
                  Insert: {
                    "accounting_group_id"?: string | null,"created_at"?: string | null,"id"?: string,"name": string,"type": string,"updated_at"?: string | null
                  }
                  Update: {
                    "accounting_group_id"?: string | null,"created_at"?: string | null,"id"?: string,"name"?: string,"type"?: string,"updated_at"?: string | null
                  }
                  Relationships: [
                    {
      foreignKeyName: "roles_accounting_group_id_fkey"
      columns: ["accounting_group_id"]
isOneToOne: false
      referencedRelation: "accounting_groups"
      referencedColumns: ["id"]
    }
                  ]
                },"subsidy_item_conversions": {
                  Row: {
                    "attached_transactions": NonNullable<Json>,"classification": string,"converted_at": string,"converted_by": string,"id": string,"item_before": NonNullable<Json>,"item_version_after": number,"legacy_virtual": NonNullable<Json>,"operation_id": string,"reason": string,"report_delta": NonNullable<Json>,"schema_version": number,"subsidy_item_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "attached_transactions"?: NonNullable<Json>,"classification": string,"converted_at"?: string,"converted_by": string,"id"?: string,"item_before": NonNullable<Json>,"item_version_after": number,"legacy_virtual": NonNullable<Json>,"operation_id": string,"reason": string,"report_delta": NonNullable<Json>,"schema_version"?: number,"subsidy_item_id": string
                  }
                  Update: {
                    "attached_transactions"?: NonNullable<Json>,"classification"?: string,"converted_at"?: string,"converted_by"?: string,"id"?: string,"item_before"?: NonNullable<Json>,"item_version_after"?: number,"legacy_virtual"?: NonNullable<Json>,"operation_id"?: string,"reason"?: string,"report_delta"?: NonNullable<Json>,"schema_version"?: number,"subsidy_item_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "subsidy_item_conversions_converted_by_fkey"
      columns: ["converted_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    }
                  ]
                },"subsidy_item_filings": {
                  Row: {
                    "filed_at": string,"filed_by": string,"filing_no": number,"from_status": Database["public"]['Enums']["subsidy_status"],"id": string,"item_version": number,"operation_id": string,"reason": string | null,"receipt_paths": (string)[],"snapshot": NonNullable<Json>,"snapshot_sha256": string,"subsidy_item_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "filed_at"?: string,"filed_by": string,"filing_no": number,"from_status": Database["public"]['Enums']["subsidy_status"],"id"?: string,"item_version": number,"operation_id": string,"reason"?: string | null,"receipt_paths"?: (string)[],"snapshot": NonNullable<Json>,"snapshot_sha256": string,"subsidy_item_id": string
                  }
                  Update: {
                    "filed_at"?: string,"filed_by"?: string,"filing_no"?: number,"from_status"?: Database["public"]['Enums']["subsidy_status"],"id"?: string,"item_version"?: number,"operation_id"?: string,"reason"?: string | null,"receipt_paths"?: (string)[],"snapshot"?: NonNullable<Json>,"snapshot_sha256"?: string,"subsidy_item_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "subsidy_item_filings_filed_by_fkey"
      columns: ["filed_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_item_filings_subsidy_item_id_fkey"
      columns: ["subsidy_item_id"]
isOneToOne: false
      referencedRelation: "subsidy_items"
      referencedColumns: ["id"]
    }
                  ]
                },"subsidy_item_links": {
                  Row: {
                    "actual_quantity": number | null,"actual_unit_price": number | null,"allocated_amount": number,"created_at": string,"created_by": string,"id": string,"purchase_note": string | null,"role": string,"subsidy_item_id": string,"transaction_id": string,"updated_at": string
                  }
                  ComputedFields: never
                  Insert: {
                    "actual_quantity"?: number | null,"actual_unit_price"?: number | null,"allocated_amount": number,"created_at"?: string,"created_by": string,"id"?: string,"purchase_note"?: string | null,"role": string,"subsidy_item_id": string,"transaction_id": string,"updated_at"?: string
                  }
                  Update: {
                    "actual_quantity"?: number | null,"actual_unit_price"?: number | null,"allocated_amount"?: number,"created_at"?: string,"created_by"?: string,"id"?: string,"purchase_note"?: string | null,"role"?: string,"subsidy_item_id"?: string,"transaction_id"?: string,"updated_at"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "subsidy_item_links_created_by_fkey"
      columns: ["created_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_item_links_subsidy_item_id_fkey"
      columns: ["subsidy_item_id"]
isOneToOne: false
      referencedRelation: "subsidy_items"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_item_links_transaction_id_fkey"
      columns: ["transaction_id"]
isOneToOne: false
      referencedRelation: "transactions"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_item_links_transaction_id_fkey"
      columns: ["transaction_id"]
isOneToOne: false
      referencedRelation: "v_ledger_transactions"
      referencedColumns: ["id"]
    }
                  ]
                },"subsidy_items": {
                  Row: {
                    "accounting_group_id": string,"actual_amount": number | null,"applicant_id": string,"approved_amount": number | null,"category": Database["public"]['Enums']["subsidy_category"],"created_at": string | null,"date": string,"deleted_at": string | null,"evidence_url": string | null,"expense_type": Database["public"]['Enums']["subsidy_expense_type"],"filing_locked": boolean,"fiscal_year_id": number,"grant_revision": number,"id": string,"income_type": Database["public"]['Enums']["income_type"],"justification": string | null,"ledger_mode": string,"name": string,"purchase_revision": number,"receipt_date": string | null,"receipt_url": string | null,"remarks": string | null,"requested_amount": number,"status": Database["public"]['Enums']["subsidy_status"],"term": number,"updated_at": string | null,"usage_period": string | null,"version": number
                  }
                  ComputedFields: never
                  Insert: {
                    "accounting_group_id": string,"actual_amount"?: number | null,"applicant_id": string,"approved_amount"?: number | null,"category": Database["public"]['Enums']["subsidy_category"],"created_at"?: string | null,"date"?: string,"deleted_at"?: string | null,"evidence_url"?: string | null,"expense_type": Database["public"]['Enums']["subsidy_expense_type"],"filing_locked"?: boolean,"fiscal_year_id": number,"grant_revision"?: number,"id"?: string,"income_type"?: Database["public"]['Enums']["income_type"],"justification"?: string | null,"ledger_mode"?: string,"name": string,"purchase_revision"?: number,"receipt_date"?: string | null,"receipt_url"?: string | null,"remarks"?: string | null,"requested_amount": number,"status"?: Database["public"]['Enums']["subsidy_status"],"term"?: number,"updated_at"?: string | null,"usage_period"?: string | null,"version"?: number
                  }
                  Update: {
                    "accounting_group_id"?: string,"actual_amount"?: number | null,"applicant_id"?: string,"approved_amount"?: number | null,"category"?: Database["public"]['Enums']["subsidy_category"],"created_at"?: string | null,"date"?: string,"deleted_at"?: string | null,"evidence_url"?: string | null,"expense_type"?: Database["public"]['Enums']["subsidy_expense_type"],"filing_locked"?: boolean,"fiscal_year_id"?: number,"grant_revision"?: number,"id"?: string,"income_type"?: Database["public"]['Enums']["income_type"],"justification"?: string | null,"ledger_mode"?: string,"name"?: string,"purchase_revision"?: number,"receipt_date"?: string | null,"receipt_url"?: string | null,"remarks"?: string | null,"requested_amount"?: number,"status"?: Database["public"]['Enums']["subsidy_status"],"term"?: number,"updated_at"?: string | null,"usage_period"?: string | null,"version"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "subsidy_items_accounting_group_id_fkey"
      columns: ["accounting_group_id"]
isOneToOne: false
      referencedRelation: "accounting_groups"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_items_applicant_id_fkey"
      columns: ["applicant_id"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "subsidy_items_fiscal_year_id_fkey"
      columns: ["fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["year"]
    }
                  ]
                },"system_config": {
                  Row: {
                    "description": string | null,"key": string,"value": string
                  }
                  ComputedFields: never
                  Insert: {
                    "description"?: string | null,"key": string,"value": string
                  }
                  Update: {
                    "description"?: string | null,"key"?: string,"value"?: string
                  }
                  Relationships: [
                    
                  ]
                },"transactions": {
                  Row: {
                    "accounting_group_id": string,"amount": number,"approval_status": Database["public"]['Enums']["approval_status"],"approved_at": string | null,"approved_by": string | null,"created_at": string | null,"created_by": string | null,"date": string,"deleted_at": string | null,"description": string,"financial_account_id": string,"fiscal_year_id": number,"id": string,"receipt_url": string | null,"rejected_reason": string | null,"remarks": string | null,"subsidy_item_id": string | null,"subsidy_purchase_revision": number,"transaction_kind": string,"transfer_id": string | null,"updated_at": string | null,"version": number,"amount_abs": number | null
                  }
                  ComputedFields: "amount_abs"
                  Insert: {
                    "accounting_group_id": string,"amount": number,"approval_status"?: Database["public"]['Enums']["approval_status"],"approved_at"?: string | null,"approved_by"?: string | null,"created_at"?: string | null,"created_by"?: string | null,"date": string,"deleted_at"?: string | null,"description": string,"financial_account_id": string,"fiscal_year_id": number,"id"?: string,"receipt_url"?: string | null,"rejected_reason"?: string | null,"remarks"?: string | null,"subsidy_item_id"?: string | null,"subsidy_purchase_revision"?: number,"transaction_kind": string,"transfer_id"?: string | null,"updated_at"?: string | null,"version"?: number
                  }
                  Update: {
                    "accounting_group_id"?: string,"amount"?: number,"approval_status"?: Database["public"]['Enums']["approval_status"],"approved_at"?: string | null,"approved_by"?: string | null,"created_at"?: string | null,"created_by"?: string | null,"date"?: string,"deleted_at"?: string | null,"description"?: string,"financial_account_id"?: string,"fiscal_year_id"?: number,"id"?: string,"receipt_url"?: string | null,"rejected_reason"?: string | null,"remarks"?: string | null,"subsidy_item_id"?: string | null,"subsidy_purchase_revision"?: number,"transaction_kind"?: string,"transfer_id"?: string | null,"updated_at"?: string | null,"version"?: number
                  }
                  Relationships: [
                    {
      foreignKeyName: "transactions_accounting_group_id_fkey"
      columns: ["accounting_group_id"]
isOneToOne: false
      referencedRelation: "accounting_groups"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_approved_by_fkey"
      columns: ["approved_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_created_by_fkey"
      columns: ["created_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_financial_account_id_fkey"
      columns: ["financial_account_id"]
isOneToOne: false
      referencedRelation: "financial_accounts"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_fiscal_year_id_fkey"
      columns: ["fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["year"]
    },{
      foreignKeyName: "transactions_subsidy_item_id_fkey"
      columns: ["subsidy_item_id"]
isOneToOne: false
      referencedRelation: "subsidy_items"
      referencedColumns: ["id"]
    }
                  ]
                },"user_roles": {
                  Row: {
                    "created_at": string | null,"id": string,"role_id": string,"user_id": string
                  }
                  ComputedFields: never
                  Insert: {
                    "created_at"?: string | null,"id"?: string,"role_id": string,"user_id": string
                  }
                  Update: {
                    "created_at"?: string | null,"id"?: string,"role_id"?: string,"user_id"?: string
                  }
                  Relationships: [
                    {
      foreignKeyName: "user_roles_role_id_fkey"
      columns: ["role_id"]
isOneToOne: false
      referencedRelation: "roles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "user_roles_user_id_fkey"
      columns: ["user_id"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    }
                  ]
                }
          }
          Views: {
            "v_ledger_transactions": {
                  Row: {
                    "accounting_group_id": string,"amount": number,"approval_status": Database["public"]['Enums']["approval_status"],"approved_by": string | null,"approved_by_name": string | null,"created_by": string | null,"created_by_name": string | null,"date": string,"description": string,"financial_account_id": string,"financial_account_name": string | null,"fiscal_year_id": number,"id": string,"receipt_url": string | null,"rejected_reason": string | null,"remarks": string | null,"subsidy_item_id": string | null,"transaction_kind": string,"transfer_id": string | null
                  }
                  ComputedFields: never
                  Relationships: [
                    {
      foreignKeyName: "transactions_accounting_group_id_fkey"
      columns: ["accounting_group_id"]
isOneToOne: false
      referencedRelation: "accounting_groups"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_approved_by_fkey"
      columns: ["approved_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_created_by_fkey"
      columns: ["created_by"]
isOneToOne: false
      referencedRelation: "profiles"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_financial_account_id_fkey"
      columns: ["financial_account_id"]
isOneToOne: false
      referencedRelation: "financial_accounts"
      referencedColumns: ["id"]
    },{
      foreignKeyName: "transactions_fiscal_year_id_fkey"
      columns: ["fiscal_year_id"]
isOneToOne: false
      referencedRelation: "fiscal_years"
      referencedColumns: ["year"]
    },{
      foreignKeyName: "transactions_subsidy_item_id_fkey"
      columns: ["subsidy_item_id"]
isOneToOne: false
      referencedRelation: "subsidy_items"
      referencedColumns: ["id"]
    }
                  ]
                }
          }
          Functions: {
            "amount_abs":
{ Args: { "t": Omit<Database["public"]['Tables']["transactions"]['Row'], Database["public"]['Tables']["transactions"]['ComputedFields']> }; Returns: number
                           },
"audit_member_password_reset_request":
{ Args: { "p_user_id": string }; Returns: string
                           },
"can_file_into_group":
{ Args: { "p_group_id": string }; Returns: boolean
                           },
"can_read_group":
{ Args: { "p_group_id": string }; Returns: boolean
                           },
"can_read_own_group_metadata":
{ Args: { "p_group_id": string }; Returns: boolean
                           },
"can_read_receipt":
{ Args: { "p_path": string,"p_supabase_origin": string }; Returns: boolean
                           },
"can_view_club_ledger":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"cancel_subsidy_grant":
{ Args: { "p_dry_run"?: boolean,"p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_transaction_id": string }; Returns: Json
                           },
"claim_receipt_cleanup":
{ Args: { "p_owner_id": string,"p_path": string }; Returns: boolean
                           },
"complete_subsidy_grant_items":
{ Args: { "p_dry_run"?: boolean,"p_expected_items": Json,"p_reason"?: string }; Returns: Json
                           },
"confirm_subsidy_grant":
{ Args: { "p_dry_run"?: boolean,"p_expected_items": Json,"p_expected_tx_version": number,"p_item_completions": Json,"p_overpayment_confirmed"?: boolean,"p_reason"?: string,"p_transaction_id": string }; Returns: Json
                           },
"convert_subsidy_to_linked":
{ Args: { "p_dry_run"?: boolean,"p_expected_report_delta": Json,"p_expected_status": Database["public"]['Enums']["subsidy_status"],"p_expected_version": number,"p_id": string,"p_reason": string,"p_verified_transactions": Json }; Returns: Json
                           },
"correct_linked_purchase_allocation":
{ Args: { "p_allocations": Json,"p_dry_run": boolean,"p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_transaction_id": string }; Returns: Json
                           },
"create_accounting_group":
{ Args: { "p_amount"?: number,"p_carryover_amount"?: number,"p_fiscal_year"?: number,"p_name": string,"p_type": string }; Returns: string
                           },
"create_fiscal_year_budgets":
{ Args: { "p_budgets": Json,"p_year": number }; Returns: number
                           },
"create_subsidy_grant":
{ Args: { "p_allocations": Json,"p_expected_items": Json,"p_grant": Json,"p_transaction_id": string }; Returns: Json
                           },
"create_transfer":
{ Args: { "p_amount": number,"p_created_by"?: string,"p_date": string,"p_description": string,"p_from_account_id": string,"p_receipt_url"?: string,"p_remarks"?: string,"p_to_account_id": string }; Returns: string
                           },
"custom_access_token_hook":
{ Args: { "event": Json }; Returns: Json
                           },
"decide_linked_purchase":
{ Args: { "p_decision": string,"p_expected_items": Json,"p_expected_tx_version": number,"p_financial_account_id": string,"p_reason": string,"p_receipt_confirmations": Json,"p_transaction_id": string }; Returns: Json
                           },
"delete_group_year_data":
{ Args: { "p_fiscal_year": number,"p_group_id": string }; Returns: undefined
                           },
"delete_linked_purchase":
{ Args: { "p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_transaction_id": string }; Returns: Json
                           },
"delete_transfer":
{ Args: { "p_expected_from_version": number,"p_expected_to_version": number,"p_transfer_id": string }; Returns: number
                           },
"get_budget_usage":
{ Args: { "p_fiscal_year_id": number }; Returns: {
              "accounting_group_id": string,"expenses": number,"income": number,"pending": number
            }[]
                           },
"get_cash_balances_as_of":
{ Args: { "p_dates": (string)[] }; Returns: {
              "as_of": string,"balance": number
            }[]
                           },
"get_subsidy_conversion_inventory":
{ Args: Record<PropertyKey, never>; Returns: Json
                           },
"get_wallet_balances":
{ Args: { "p_fiscal_year_id"?: number }; Returns: {
              "balance": number,"id": string,"is_active": boolean,"name": string
            }[]
                           },
"has_role":
{ Args: { "role_name": string }; Returns: boolean
                           },
"initialize_member":
{ Args: { "p_grade": number,"p_name": string,"p_student_number": string,"p_user_id": string }; Returns: string
                           },
"is_accounting_or_admin":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_active_member":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_admin":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_club_group":
{ Args: { "p_accounting_group_id": string }; Returns: boolean
                           },
"is_officer_reader":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_receipt_path_owned_by_caller":
{ Args: { "p_path": string }; Returns: boolean
                           },
"is_restricted_api_writer":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_tier7":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"is_valid_cash_foreign_items":
{ Args: { "p_items": Json }; Returns: boolean
                           },
"link_existing_subsidy_purchase":
{ Args: { "p_allocations": Json,"p_expected_items": Json,"p_expected_tx_version": number,"p_transaction_id": string }; Returns: Json
                           },
"list_receipt_cleanup_candidates":
{ Args: { "p_limit": number,"p_min_age": string }; Returns: {
              "claimed": boolean,"created_at": string,"owner_id": string,"path": string,"verified_at": string
            }[]
                           },
"mark_receipt_upload_verified":
{ Args: { "p_owner_id": string,"p_path": string }; Returns: boolean
                           },
"password_change_pending":
{ Args: Record<PropertyKey, never>; Returns: boolean
                           },
"rate_limit_hit":
{ Args: { "p_bucket": string,"p_key": string,"p_max": number,"p_window_seconds": number }; Returns: {
              "allowed": boolean,"remaining": number,"reset_at": string
            }[]
                           },
"readable_group_ids":
{ Args: Record<PropertyKey, never>; Returns: (string)[]
                           },
"receipt_reference_name":
{ Args: { "p_value": string }; Returns: string
                           },
"receipt_visibility_path":
{ Args: { "p_supabase_origin": string,"p_value": string }; Returns: string
                           },
"record_subsidy_purchase":
{ Args: { "p_allocations": Json,"p_expected_items": Json,"p_purchase": Json,"p_transaction_id": string }; Returns: Json
                           },
"retire_member":
{ Args: { "p_user_id": string }; Returns: string
                           },
"set_subsidy_status":
{ Args: { "p_approved_amount"?: number,"p_dry_run"?: boolean,"p_expected_from": Database["public"]['Enums']["subsidy_status"],"p_expected_version": number,"p_id": string,"p_partial_purchase_confirmed"?: boolean,"p_reason"?: string,"p_to": Database["public"]['Enums']["subsidy_status"] }; Returns: Json
                           },
"soft_delete_member":
{ Args: { "p_user_id": string }; Returns: string
                           },
"soft_delete_subsidy_item":
{ Args: { "p_id": string }; Returns: string
                           },
"toggle_accounting_group_active":
{ Args: { "p_group_id": string,"p_is_active": boolean }; Returns: string
                           },
"unlink_subsidy_purchase":
{ Args: { "p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_transaction_id": string }; Returns: Json
                           },
"update_linked_purchase":
{ Args: { "p_allocations": Json,"p_changes": Json,"p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_transaction_id": string }; Returns: Json
                           },
"update_member":
{ Args: { "p_grade": number,"p_name": string,"p_role_ids": (string)[],"p_student_number": string,"p_user_id": string }; Returns: string
                           },
"update_own_subsidy_item":
{ Args: { "p_expected_status": Database["public"]['Enums']["subsidy_status"],"p_id": string,"p_patch": Json }; Returns: Json
                           },
"update_transfer":
{ Args: { "p_amount": number,"p_date": string,"p_description": string,"p_expected_from_version": number,"p_expected_to_version": number,"p_from_account_id": string,"p_remarks"?: string,"p_to_account_id": string,"p_transfer_id": string }; Returns: string
                           },
"upsert_budget":
{ Args: { "p_amount": number,"p_carryover_amount"?: number,"p_fiscal_year"?: number,"p_group_id": string }; Returns: string
                           },
"void_subsidy_grant":
{ Args: { "p_dry_run"?: boolean,"p_expected_items": Json,"p_expected_tx_version": number,"p_reason": string,"p_recording_error_confirmed": boolean,"p_transaction_id": string }; Returns: Json
                           }
          }
          Enums: {
            "approval_status": "pending"|"accepted"|"approved"|"rejected"|"receipt_received"|"refunded"|"received","income_type": "income"|"expense","subsidy_category": "activity"|"league"|"special","subsidy_expense_type": "facility"|"participation"|"equipment"|"registration"|"travel"|"accommodation"|"other"|"tournament"|"expensive_goods","subsidy_status": "pending"|"approved"|"rejected"|"paid"|"receipt_submitted"|"receipt_received"|"unexecuted"|"application_rejected"|"accounting_received"|"application_in_progress"
          }
          CompositeTypes: {
            [_ in never]: never
          }
        }
}

type DatabaseWithoutInternals = Omit<Database, '__InternalSupabase'>

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
  ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
      Row: infer R
    }
    ? R
    : never
  : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
  ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
      Insert: infer I
    }
    ? I
    : never
  : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never
> = DefaultSchemaTableNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
  ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
      Update: infer U
    }
    ? U
    : never
  : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never
> = DefaultSchemaEnumNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
  ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
  : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never
> = PublicCompositeTypeNameOrOptions extends { schema: keyof DatabaseWithoutInternals }
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
  ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
  : never

export const Constants = {
  "graphql_public": {
          Enums: {
            
          }
        },"public": {
          Enums: {
            "approval_status": ["pending", "accepted", "approved", "rejected", "receipt_received", "refunded", "received"],"income_type": ["income", "expense"],"subsidy_category": ["activity", "league", "special"],"subsidy_expense_type": ["facility", "participation", "equipment", "registration", "travel", "accommodation", "other", "tournament", "expensive_goods"],"subsidy_status": ["pending", "approved", "rejected", "paid", "receipt_submitted", "receipt_received", "unexecuted", "application_rejected", "accounting_received", "application_in_progress"]
          }
        }
} as const
