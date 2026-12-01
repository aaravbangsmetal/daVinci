---
name: protocol-change
description: Change a daVinci socket message, control method, client C ABI or persisted schema.
---

# Contract change

Obtain package ownership and make this a separate change before dependent code.

1. Update `docs/protocol.md`, schema/header and `docs/decisions.md` when applicable.
2. State old/new behavior, limits, trust, ordering, retry and version-mismatch behavior.
3. Add types or optional fields; do not reinterpret existing data. Validate before allocation.
4. Add golden vectors and malformed, partial, duplicate, gap and oversized cases.
5. Fuzz decode. Test both roles, an older peer and an unknown value.
6. For persistence, add forward migration and recovery with a copied corrupt fixture.
7. For C ABI, test size/version fields, ownership and unsupported results.

Stop if live sessions would be killed or data lost without an explicit user choice.
