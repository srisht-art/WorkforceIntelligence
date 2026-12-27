# WI-TDC-001: Transformation Data Contract

- **Document ID:** WI-TDC-001
- **Version:** 0.2 — Owner Decisions Incorporated
- **Previous Version:** 0.1 (preserved unchanged)
- **Status:** **APPROVED (2026-12-26)** — Owner-approved for P2 implementation.
- **Change Type:** Documentation-only contract revision
- **Implementation Status:** Not implemented by this revision.

## 1. Purpose

This revision clarifies the canonical business payload used for `canonical_business_hash`.

It incorporates the owner's explicit decision that derived reporting attributes are excluded from the canonical business hash.

Existing field mappings, validation rules, nullability rules, and transformation requirements from v0.1 remain unchanged unless explicitly amended here.

## 2. Canonical Business Payload

The canonical business payload contains exactly these ten source business fields:

1. `Department`
2. `JobLevel`
3. `Gender`
4. `Age`
5. `JobRole`
6. `Attrition`
7. `MonthlyIncome`
8. `PerformanceRating`
9. `YearsAtCompany`
10. `YearsSinceLastPromotion`

No additional reporting or processing fields may be silently added.

## 3. Explicitly Excluded Derived Attributes

The following derived attributes are excluded from `canonical_business_hash`:

- `age_band`
- `tenure_band`

They are reporting and aggregation attributes derived from canonical business data.

Their exclusion ensures that changes to reporting classifications do not independently change the canonical business identity of an otherwise unchanged source record.

The approved age-band and tenure-band definitions remain governed by their respective approved decisions.

## 4. Canonicalization Rules

The following defaults are approved:

| Property | Rule |
|---|---|
| Decimal rounding | `ROUND_HALF_UP` |
| Floating-point input | Reject binary floating-point input |
| Decimal representation | Fixed-point string |
| Negative zero | Normalize to `0.00` |
| Unicode normalization | NFC |
| JSON key ordering | `sort_keys=True` |
| JSON escaping | `ensure_ascii=False` |
| JSON separators | `(',', ':')` |
| Encoding | UTF-8 |
| Hash algorithm | SHA-256 |

`MonthlyIncome` must use the approved decimal normalization and fixed-point string representation.

Integer fields remain JSON integers. Null values remain JSON `null`.

The existing v0.1 field-specific types and validation rules continue to govern the other fields.

## 5. Hash Construction

The approved serialization procedure is:

1. Construct the payload using exactly the ten canonical business fields.
2. Exclude derived reporting attributes and processing metadata.
3. Apply the approved field normalization.
4. Serialize using deterministic JSON:

   `json.dumps(payload, sort_keys=True, ensure_ascii=False, separators=(',', ':'))`

5. Encode the serialized JSON as UTF-8.
6. Calculate SHA-256 over the resulting bytes.
7. Represent the digest using hexadecimal output.

The JSON serializer's sorted-key behavior determines the serialized key order. Implementations must not independently introduce a different field ordering or serialization convention.

## 6. Excluded Processing Metadata

The following remain excluded from `canonical_business_hash`, consistent with PRD v1.7 §7.4:

- Source-row position.
- Batch identifiers.
- Job or execution identifiers.
- Processing timestamps.
- Warning flags.
- Lineage metadata.

## 7. Version and Change Control

This revision does not alter the existing v0.1 source-field mapping or validation contract.

Any future change to the canonical payload, normalization, serialization, or hashing procedure requires a versioned contract amendment and explicit approval.

## 8. Final Status

**WI-TDC-001 v0.2 — Proposed — Pending Formal Approval**

Owner decisions concerning canonical field membership and derived reporting attribute exclusion have been incorporated.

No implementation or database changes are authorized by this document.
