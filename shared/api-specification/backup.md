# eekr Vault portable v1

A UTF-8 JSON envelope: version=1, salt=Base64(16 random bytes), combined=Base64(nonce || ciphertext || tag), where nonce is 12 random bytes and AES-GCM tag is 16 bytes. Key: PBKDF2-HMAC-SHA256 with 600000 iterations and 32-byte output; password UTF-8, independently supplied by the user. AAD UTF-8: eekrDnevnik.backup.v1. Plaintext limit 16 MiB.

Encrypted payload: version, notes, localTasks (id/subject/text/date/priority), done (local IDs only), notebook, checklists, reminders, goals, flashcards. Entry deadline is Unix milliseconds, not Apple reference-date seconds. No tokens, server account objects, stored API responses, file URLs or binaries. Import merges by stable local identifiers, existing entries win.

Fixture study-backup.json is synthetic, generated with a public test phrase and fixed salt/nonce exclusively for interoperability testing. Real exports always use random salt and nonce.
