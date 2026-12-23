# HeartTalk Admin Control Center 2.0 — Isolated Preview

This folder is deliberately separate from the existing `admin/` application.

## Safety boundary
- Existing `admin/index.html` and all existing source files are unchanged.
- No Supabase tables, migrations, policies, Edge Functions, storage objects, wallet/payment/withdrawal records, or production settings were changed.
- The preview has no Supabase client and performs no reads or writes.
- Metrics display em dashes rather than fabricated sample values.
- The UI is a design/interaction preview, not a production-ready admin application.

## Included in this preview
- Midnight Navy / Violet / Teal visual system.
- Overview and planned analytics sections.
- Separate Male Support and Female Support queues.
- Super Admin combined support concept.
- Advertisement reporting placeholders with clear integration boundary.
- Host verification, finance, calls, gifts, safety, notifications, staff permissions, system health, and Play Store checklist sections.
- Responsive navigation for desktop and mobile.

## Required before production integration
1. Map every displayed metric to an existing verified database query or documented external provider.
2. Design additive database changes only where required; review SQL and RLS before execution.
3. Enforce Male/Female queue access on the server/database, not only in the UI.
4. Implement realtime inbox, agent assignment, internal notes, attachments and audit events with tested authorization.
5. Integrate ad providers or in-app ad event tracking; do not treat push campaigns as ads.
6. Reuse existing payment and manual UPI payout RPCs; do not create an alternate payout path.
7. Run regression, security, desktop/mobile and Android WebView tests.
8. Keep production deployment and PR merge separate and require explicit approval.

## Preview
Open `admin-v2-preview/index.html` from this branch in a local/static preview environment. It is not linked from the production admin navigation.
