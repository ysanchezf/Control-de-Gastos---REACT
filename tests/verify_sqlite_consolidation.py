"""Verifica el traslado local sobre fixtures temporales; nunca usa bases del usuario."""
import json, os, pathlib, shutil, sqlite3, subprocess, tempfile, zipfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
PWSH = os.environ.get('PWSH', 'pwsh')

def fixture(root):
    for name in ['scripts','Backend/App_Data/keys','App_Data/keys','server/App_Data/keys']:
        (root/name).mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT/'scripts/Consolidar-Sqlite.ps1', root/'scripts')
    (root/'Backend/appsettings.json').write_text(json.dumps({'ConnectionStrings':{'DemoConnection':'Data Source=../App_Data/react-demo.db'},'AppSettings':{'NombreAplicacion':'Conservar'}}))
    (root/'App_Data/keys/antigua.xml').write_text('clave anterior')
    (root/'Backend/App_Data/keys/actual.xml').write_text('clave actual')
    for path, amount in [('App_Data/react-demo.db',1250.75),('server/App_Data/react-demo.db',99)]:
        with sqlite3.connect(root/path) as db:
            db.execute('CREATE TABLE Gastos (Id INTEGER PRIMARY KEY, Monto REAL)')
            db.execute('INSERT INTO Gastos VALUES (1,?)',(amount,))

def run(root):
    return subprocess.run([PWSH,'-NoProfile','-File',str(root/'scripts/Consolidar-Sqlite.ps1')],capture_output=True,text=True)

with tempfile.TemporaryDirectory() as temp:
    root=pathlib.Path(temp)/'normal';fixture(root)
    selected=(root/'App_Data/react-demo.db').read_bytes()
    older=(root/'server/App_Data/react-demo.db').read_bytes()
    result=run(root);assert result.returncode == 0,result.stderr
    assert (root/'Backend/App_Data/react-demo.db').read_bytes()==selected
    assert not (root/'App_Data/react-demo.db').exists() and not (root/'server/App_Data/react-demo.db').exists()
    assert len(list(root.rglob('*.db'))) == 1
    assert (root/'Backend/App_Data/keys/actual.xml').read_text()=='clave actual'
    assert (root/'Backend/App_Data/keys/antigua.xml').read_text()=='clave anterior'
    with zipfile.ZipFile(next((root/'local-backups').glob('*.zip'))) as archive:
        assert archive.testzip() is None
        assert archive.read('App_Data/react-demo.db')==selected
        assert archive.read('server/App_Data/react-demo.db')==older
    settings=json.loads((root/'Backend/appsettings.json').read_text(encoding='utf-8-sig'))
    assert settings['ConnectionStrings']['DemoConnection']=='Data Source=App_Data/react-demo.db'
    assert settings['AppSettings']['NombreAplicacion']=='Conservar'
    assert run(root).returncode==0

    root=pathlib.Path(temp)/'conflict';fixture(root)
    (root/'Backend/App_Data/react-demo.db').write_bytes(b'no sobrescribir')
    result=run(root);assert result.returncode!=0
    assert (root/'Backend/App_Data/react-demo.db').read_bytes()==b'no sobrescribir'
    assert (root/'App_Data/react-demo.db').exists() and (root/'server/App_Data/react-demo.db').exists()
    assert not (root/'local-backups').exists()

    root=pathlib.Path(temp)/'keys';fixture(root)
    (root/'Backend/App_Data/keys/antigua.xml').write_text('distinta')
    assert run(root).returncode!=0
    assert (root/'App_Data/react-demo.db').exists() and not (root/'Backend/App_Data/react-demo.db').exists()

    root=pathlib.Path(temp)/'missing';fixture(root)
    (root/'App_Data/react-demo.db').unlink()
    assert run(root).returncode!=0
    assert (root/'server/App_Data/react-demo.db').exists() and not (root/'Backend/App_Data/react-demo.db').exists()

    # WAL pendiente: el traslado debe incluir el registro todavia no consolidado en el .db.
    root=pathlib.Path(temp)/'wal';fixture(root)
    subprocess.run(['python','-c', '''import sqlite3,os,sys
c=sqlite3.connect(sys.argv[1]);c.execute('PRAGMA journal_mode=WAL');c.execute('PRAGMA wal_autocheckpoint=0');c.execute('INSERT INTO Gastos VALUES (2,456.50)');c.commit();os._exit(0)''',str(root/'App_Data/react-demo.db')],check=True)
    assert (root/'App_Data/react-demo.db-wal').exists()
    result=run(root);assert result.returncode==0,result.stderr
    with sqlite3.connect(root/'Backend/App_Data/react-demo.db') as db:
        assert db.execute('SELECT Monto FROM Gastos WHERE Id=2').fetchone()[0]==456.5
print('OK: base seleccionada, otra retirada con ZIP verificado, claves conservadas, configuracion, repeticion segura, conflictos, origen ausente y WAL pendiente.')
