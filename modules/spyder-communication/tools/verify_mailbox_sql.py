#!/usr/bin/env python3
"""Execute SQL extracted from mailbox.rs; NOT a Rust or E2EE test."""
from pathlib import Path
import hashlib, re, sqlite3, tempfile
src=(Path(__file__).resolve().parents[1]/'src/mailbox.rs').read_text()
schema=re.search(r'const SCHEMA:&str=r#"(.*?)"#;',src,re.S).group(1)
statements=set(re.findall(r'"((?:INSERT INTO|UPDATE |DELETE FROM|SELECT ).*?)"',src))
def sql(prefix):
    found=[s for s in statements if s.startswith(prefix)]
    assert len(found)==1,(prefix,found)
    return found[0]
def digest(domain,*parts):
    h=hashlib.sha256(domain)
    for p in parts:h.update(len(p).to_bytes(8,'big'));h.update(p)
    return h.digest()
read=b'R'*32; write=b'W'*32
box=digest(b'SPYDER-MAILBOX-READ-V1',read)
other=digest(b'SPYDER-MAILBOX-READ-V1',b'O'*32)
writer=digest(b'SPYDER-MAILBOX-WRITE-V1',write)
frame=b'opaque test bytes'; pkt=digest(b'SPYDER-MAILBOX-PACKET-V1',box,b'\x01\x03',frame)
assert pkt!=digest(b'SPYDER-MAILBOX-PACKET-V1',other,b'\x01\x03',frame)
with tempfile.TemporaryDirectory() as td:
    db=Path(td)/'test.sqlite'; c=sqlite3.connect(db);c.executescript(schema)
    c.execute(sql('INSERT INTO mailboxes'),(box,writer,100));c.execute(sql('INSERT INTO mailboxes'),(other,writer,100))
    c.execute(sql('INSERT INTO packets'),(box,pkt,3,frame,50));c.commit();c.close()
    c=sqlite3.connect(db);c.executescript(schema)
    fetch=sql('SELECT id,kind,body FROM packets')
    assert c.execute(fetch,(box,4)).fetchall()==[(pkt,3,frame)]
    assert c.execute(fetch,(other,4)).fetchall()==[]
    try:c.execute(sql('INSERT INTO packets'),(box,pkt,3,frame,60))
    except sqlite3.IntegrityError:pass
    else:raise AssertionError('duplicate row accepted')
    c.execute(sql('UPDATE packets SET body=NULL'),(other,pkt));assert c.execute(fetch,(box,4)).fetchall()
    c.execute(sql('UPDATE packets SET body=NULL'),(box,pkt));assert not c.execute(fetch,(box,4)).fetchall()
    assert c.execute(sql('SELECT EXISTS(SELECT 1 FROM packets'),(box,pkt)).fetchone()==(1,)
    c.execute(sql('DELETE FROM packets'),(49,));assert c.execute(sql('SELECT EXISTS(SELECT 1 FROM packets'),(box,pkt)).fetchone()==(1,)
    c.execute(sql('DELETE FROM packets'),(50,));assert c.execute(sql('SELECT EXISTS(SELECT 1 FROM packets'),(box,pkt)).fetchone()==(0,)
    c.execute(sql('INSERT INTO packets'),(box,pkt,3,frame,90));c.execute(sql('DELETE FROM mailboxes WHERE lease<='),(100,));assert c.execute('SELECT COUNT(*) FROM packets').fetchone()==(0,)
    c.execute(sql('INSERT INTO mailboxes'),(box,writer,200));c.execute(sql('INSERT INTO mailboxes'),(other,writer,200))
    c.execute(sql('INSERT INTO packets'),(box,pkt,3,frame,150));c.execute(sql('DELETE FROM mailboxes WHERE id='),(box,));assert c.execute('SELECT COUNT(*) FROM packets').fetchone()==(0,)
    assert c.execute('SELECT COUNT(*) FROM mailboxes').fetchone()==(1,)
    c.commit();c.close()
print('PASS: source SQL persistence, isolation, unique packet ID, delete tombstone, expiry, cascade; independent SHA-256 domain check. Rust not executed.')
