# Spyder Card — native/Web contract 1.0

Status: additive client candidate, **not deployed**. Canonical origin is `https://id.spyder.ac`. Web Card 06 / OpenAPI 07 remains authoritative for public routes, data and physical card links. Native gateway adds bearer-based aliases on the same underlying service, not an independent registry.

## Ownership and gateway

| Native route | Scope | Requirements | Success |
|---|---|---|---|
| GET /api/v1/identity/spaces/{spaceId}/cards | spaces.read | Existing active identity device session; current owner ACL | 200 array of CardLink |
| POST /api/v1/identity/spaces/{spaceId}/cards | spaces.write | Owner; valid open current publication; valid label; atomic quotas | 201 CardLink |
| DELETE /api/v1/identity/spaces/{spaceId}/cards/{cardId} | spaces.write | Owner; existing link; revoke irreversibly, including unpublished/archived site | 204 |

Native auth is the exact Block02/04 device challenge/session contract. Active native session ID, bearer and matching response identity/session headers, no-store, no redirects, no web cookies or CSRF. Recheck ownership, active device binding and scope server-side on every request. Account epoch changes cancel pending operations. No polling, no background sync. Do not replay POST after transport failure; refresh authoritative list first. Physical IDs 32 lowercase hex reserved by server; never synthesized from a device or seed. CardLink fields id, label (trimmed, 1–60 Unicode scalars, no control characters), createdAt epoch seconds, revoked boolean. Max 10 active and 64 lifetime including revoked; server applies quota atomically. Revocation blocks its redirect and guest resolver, including if later published again. Revocation is not deletion of copies or rotation of the identity key.

Use `GET /v1/public/{handle}?space={slug}`, `GET /v1/public/cards/{cardId}`, and `GET /v1/public/{handle}/{slug}/assets/{assetId}` unchanged. The iOS public reader omits credentials, rejects redirects, validates JSON/media/no-store and expected handle/slug, projects only public content, downloads only referenced published avatar/person JPEGs within limits. No access to private drafts or authenticated asset endpoint for network exports. All public URLs use explicit slug: `https://id.spyder.ac/@handle/slug`; physical `https://id.spyder.ac/c/{id}`. Before external handoff revalidate publication and physical resolver/active link list; after generating an export revalidate again. This avoids cached/stale snapshots but does not promise atomicity across independent HTTP requests and recipient opening the link. Unlisted is not confidential.

## Formats

- Personal and business cards; business person selected from existing public person sections (not identity delegation); optionally remove visible contacts. Hidden profile contacts and bio stay out. Site design or six templates; user-selected theme for the artifact, not app chrome.
- A **local-only** additional route to make cards from local Studio projection, with no public URL, QR, NDEF or blockchain claims. Explicit confirmation before handoff of even visible fields. No contact-book access; vCard 3.0 export imports through the receiving app; standard TEXT escaping and UTF-8-safe 75-octet folding.
- QR exact HTTPS link with M correction, integer modules, four-module quiet zone, no decorative modification. Physical NFC NDEF short well-known URI record with HTTPS prefix 0x04. Export NDEF or copy URL for a third-party tag writer; no direct CoreNFC write in this build, no new NFC entitlement. NFC and QR can be copied: not cryptographic identity proof. Signature belongs to Block06.
- Two-sided 300 dpi-equivalent raster output with 3 mm bleed: NFC 85.60 × 53.98 mm, classic 90 × 50, euro 85 × 55. PDF MediaBox/BleedBox/TrimBox, RGB, two pages; not PDF/X, CMYK or a printer-specific color proof. PNG files are fixed pixel sizes with bleed, not guaranteed DPI metadata; PDF carries actual dimensions. Verify printer requirements.
- Static social PNG: 1080×1920, 1080×1350, 1080×1080, 1200×630; silent MP4 H.264 4s 24fps with short entry animation, still QR thereafter. If codec fails (not cancellation), disclose fallback PNG. Native Share Sheet for recipients and installed apps; not automated posting, print order or payment. No promise receiving service preserves QR quality.
- Protected temporary file directories, named without PII, removed after share/cancel and expired crash leftovers swept. Sharing grants the recipient its own copy; those copies are not restorable/revocable by app.
- No signed Apple Wallet pass provided: real issuer certificate, backend signing, Wallet policy and QA needed. Do not add a fake wallet badge or use the existing password Pass vault as a Wallet pass.

## Release prerequisites

`SpyderReviewedNativeDeviceAuth`, `SpyderReviewedNativeSpaces`, `SpyderReviewedNativeCards` default false. Only enable after deploying reviewed native bearer gateway, adversarial ACL and quota tests, publish/revoke/archival tests from actual Web+iOS accounts, public endpoint compatibility and signed-device build. The Web overlay studied here implements cookie-based owner card endpoints and guest public routes, not these native bearer aliases. This block adds no backend and makes no live public deployment. Local export code is available independently.
