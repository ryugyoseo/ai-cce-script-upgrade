---
name: docker-audit-cycle
description: Review selected Docker UCDOK functions against the supplied criteria and evidence, then return structured decisions for the Docker upgrade cycle.
---

Use the analysis input and selected reference excerpts in the cycle workspace. Work on the selected UCDOK functions only. Base a decision on the supplied evidence. Return DEFERRED when the evidence or an operational approval is missing.

Distinguish collection failure, confirmed absence, and effective settings. Preserve the script's RESULT and STATUS conventions. Keep XML DATA sections in the order `[판정 기준]`, `[수집]`, `[현황]`. Tie unknown counts to specific failures. Mark unverified paths as candidates. Put the overall interview request in RESULT_COMMENT. Preserve collection and judgment for an output-only request.

Return JSON matching the response schema. Include every selected UCDOK once. For CHANGE, provide the complete replacement function with its declaration and indentation preserved. Put a clarification question in confirm, and requests without an identifiable UCDOK in unassigned. On a retry, use the validation error to repair the candidate and return the full selected set.
