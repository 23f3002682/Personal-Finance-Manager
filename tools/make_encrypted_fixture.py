#!/usr/bin/env python3
"""Create a password-protected copy of the synthetic bank statement fixture.

Requires: pip install pypdf cryptography
Usage (from the project root):
    dart run tool/make_synthetic_fixtures.dart
    python tools/make_encrypted_fixture.py

The fixture contains only invented data; the password is `test1234`.
"""
from pypdf import PdfReader, PdfWriter

SRC = "test/fixtures/synthetic/bank_basic.pdf"
DST = "test/fixtures/synthetic/bank_basic_encrypted.pdf"
PASSWORD = "test1234"

reader = PdfReader(SRC)
writer = PdfWriter()
for page in reader.pages:
    writer.add_page(page)
writer.encrypt(user_password=PASSWORD, algorithm="AES-256")
with open(DST, "wb") as f:
    writer.write(f)
print(f"Wrote {DST}")
