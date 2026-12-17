"""Deploy only the owner verifier, not the app or Web.config."""
import base64
import ftplib
import io
import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid
import xml.etree.ElementTree as ET

FTP_HOST = "win8083.site4now.net"
FTP_USER = "inventoryftp"
WEB_ROOT = "https://digitaldivetech-001-site6.gtempurl.com"
TARGET = "InventoryOwnerPortal.json"
REGISTRY = "InventorySubscriptions"
MAX_CONFIG_SIZE = 16384

def checked_bytes(raw):
    if not raw or len(raw.encode("utf-8")) > MAX_CONFIG_SIZE:
        raise ValueError("Missing or oversized owner config")
    data = json.loads(raw)
    keys = {"Enabled", "Username", "Salt", "PasswordHash", "RegistryPublicKey"}
    if not isinstance(data, dict) or set(data) != keys or data["Enabled"] is not True:
        raise ValueError("Unexpected owner config fields")
    name = data["Username"]
    if not isinstance(name, str) or not 1 <= len(name) <= 128 or name.strip() != name or not name.isascii() or not all(
        c.isalnum() or c in "-_.@+" for c in name
    ) or name.lower() == "admin":
        raise ValueError("Invalid separate owner username")
    for k in ("Salt", "PasswordHash"):
        if len(base64.b64decode(data[k], validate=True)) != 32:
            raise ValueError("Invalid verifier size")
    root = ET.fromstring(data["RegistryPublicKey"])
    if root.tag != "RSAKeyValue" or root.attrib or sorted(e.tag for e in root) != ["Exponent", "Modulus"]:
        raise ValueError("Expected an RSA public key only")
    if any(len(e) or e.attrib or not e.text for e in root):
        raise ValueError("Invalid public key elements")
    if len(base64.b64decode(root.findtext("Modulus"), validate=True)) < 256:
        raise ValueError("RSA public key is too small")
    if int.from_bytes(base64.b64decode(root.findtext("Exponent"), validate=True), "big") < 3:
        raise ValueError("Invalid RSA public exponent")
    return json.dumps(data, ensure_ascii=True, separators=(",", ":")).encode("utf-8")

def check_destination(server, user):
    server = server.strip()
    if "://" not in server:
        server = "ftp://" + server
    p = urllib.parse.urlsplit(server)
    if (p.scheme not in {"ftp", "ftps", "ftpes"} or p.hostname != FTP_HOST
        or p.port not in {None, 21} or p.path not in {"", "/"} or p.query or p.fragment
        or p.username or p.password or user.strip() != FTP_USER):
        raise ValueError("Expected the scoped Inventory FTPS destination")

def ensure_folder(ftp, directory):
    current = ftp.pwd()
    try:
        try:
            ftp.cwd(directory)
        except ftplib.error_perm as e:
            if not str(e).startswith("550"):
                raise
            ftp.mkd(directory)
            ftp.cwd(directory)
    finally:
        ftp.cwd(current)

def upload(ftp, filename, data):
    ftp.storbinary("STOR " + filename, io.BytesIO(data))

def read_back(ftp, filename):
    out = io.BytesIO()
    ftp.retrbinary("RETR " + filename, out.write)
    return out.getvalue()

def prove_web_denial(ftp, nonce):
    filename = "owner-access-probe-" + nonce + ".txt"
    upload(ftp, filename, b"Non-sensitive protected-directory probe\n")
    url = WEB_ROOT + "/App_Data/" + filename
    try:
        try:
            with urllib.request.urlopen(url, timeout=15):
                raise RuntimeError("Hosting served or redirected the App_Data probe")
        except urllib.error.HTTPError as e:
            if e.code not in {403, 404} or e.geturl() != url:
                raise RuntimeError("Hosting did not directly deny the App_Data probe")
    finally:
        ftp.delete(filename)

def deploy(ftp, payload):
    nonce = uuid.uuid4().hex
    ftp.cwd("/")
    ensure_folder(ftp, "App_Data")
    ftp.cwd("App_Data")
    ensure_folder(ftp, REGISTRY)
    prove_web_denial(ftp, nonce)
    temp, backup = "owner-" + nonce + ".tmp", "owner-" + nonce + ".bak"
    try:
        found = any(os.path.basename(x).lower() == TARGET.lower() for x in ftp.nlst())
        if found and read_back(ftp, TARGET) == payload:
            return
        upload(ftp, temp, payload)
        if read_back(ftp, temp) != payload:
            raise RuntimeError("FTPS settings upload did not verify")
        old_moved = False
        if found:
            ftp.rename(TARGET, backup)
            old_moved = True
        target_written = False
        try:
            ftp.rename(temp, TARGET)
            target_written = True
            if read_back(ftp, TARGET) != payload:
                raise RuntimeError("Published owner settings did not verify")
        except Exception:
            if target_written:
                ftp.delete(TARGET)
            if old_moved:
                ftp.rename(backup, TARGET)
            raise
        if old_moved:
            ftp.delete(backup)
    finally:
        if any(os.path.basename(x) == temp for x in ftp.nlst()):
            ftp.delete(temp)

def main():
    payload = checked_bytes(os.environ.get("INVENTORY_OWNER_PORTAL_CONFIG", ""))
    check_destination(os.environ.get("FTP_SERVER", ""), os.environ.get("FTP_USERNAME", ""))
    password = os.environ.get("FTP_PASSWORD", "")
    if not password:
        raise ValueError("Missing scoped Inventory FTPS password")
    with ftplib.FTP_TLS(context=ssl.create_default_context(), timeout=25) as ftp:
        ftp.connect(FTP_HOST, 21)
        ftp.login(FTP_USER, password)
        ftp.prot_p()
        deploy(ftp, payload)
    print("Verified protected owner settings and registry directory. No application files changed.")

if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        # FTP and configuration exceptions can contain secrets; emit type only.
        print("Owner settings not verified: " + type(exc).__name__ + ". Check scoped FTPS, secret format, and App_Data protection.", file=sys.stderr)
        sys.exit(1)
