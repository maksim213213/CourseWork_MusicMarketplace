"""Run the Music Marketplace project (stdlib + PostgreSQL client tools).

python run.py setup          # create/load OLTP, create/link DWH, run ETL
python run.py etl            # synchronize source changes into the DWH
python run.py queries        # run the OLTP and OLAP analytical queries

Reads .env: PG* identify OLTP and DWH_DATABASE identifies the target on the same
PostgreSQL server. Source tables are exposed read-only via postgres_fdw.
An existing olap schema is copied from the source on first setup, preserving
legacy customer history and Power BI keys. The original schema is retained.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent
SOURCE_TABLES = ['artist','album','genre','media_type','track','employee',
                 'customer','invoice','invoice_line','playlist','playlist_track']


def literal(value):
    return "'" + str(value).replace("'", "''") + "'"


def identifier(value):
    return '"' + str(value).replace('"', '""') + '"'


def foreign_source_sql(source, host, port, user, password):
    """SQL is sent over stdin, never on the process command line or to disk."""
    options = ','.join(f'{k} {literal(v)}' for k,v in
                       [('host',host),('port',port),('dbname',source)])
    imports = []
    for schema, names in [('oltp',SOURCE_TABLES),('etl_source',['customer_history'])]:
        for name in names:
            imports.append(f"""
                IF to_regclass('{schema}.{name}') IS NULL THEN
                    IMPORT FOREIGN SCHEMA {schema} LIMIT TO ({name})
                        FROM SERVER music_oltp INTO {schema};
                ELSIF NOT EXISTS (
                    SELECT 1 FROM pg_foreign_table t JOIN pg_foreign_server s ON s.oid=t.ftserver
                    WHERE t.ftrelid=to_regclass('{schema}.{name}') AND s.srvname='music_oltp'
                ) THEN
                    RAISE EXCEPTION 'Destination {schema}.{name} is not a music_oltp foreign table';
                END IF;
            """)
    return f"""
        SET standard_conforming_strings=on;
        BEGIN;
        CREATE EXTENSION IF NOT EXISTS postgres_fdw;
        -- Refuse accidental source rebinding: ETL mirrors source deletions.
        DO $guard$ BEGIN
            IF current_database()={literal(source)} THEN
                RAISE EXCEPTION 'OLTP and DWH must be different databases';
            END IF;
            IF EXISTS (
                SELECT 1 FROM pg_foreign_server s,
                    LATERAL pg_options_to_table(s.srvoptions) o
                WHERE s.srvname='music_oltp' AND (
                    (o.option_name='dbname' AND o.option_value<>{literal(source)}) OR
                    (o.option_name='host' AND o.option_value<>{literal(host)}) OR
                    (o.option_name='port' AND o.option_value<>{literal(port)}))
            ) THEN
                RAISE EXCEPTION 'Existing warehouse is bound to a different source';
            END IF;
        END $guard$;
        CREATE SERVER IF NOT EXISTS music_oltp FOREIGN DATA WRAPPER postgres_fdw OPTIONS ({options});
        CREATE USER MAPPING IF NOT EXISTS FOR CURRENT_USER SERVER music_oltp
            OPTIONS (user {literal(user)},password {literal(password)});
        ALTER USER MAPPING FOR CURRENT_USER SERVER music_oltp
            OPTIONS (SET user {literal(user)}, SET password {literal(password)});
        CREATE SCHEMA IF NOT EXISTS oltp;
        CREATE SCHEMA IF NOT EXISTS etl_source;
        DO $imports$ BEGIN {''.join(imports)} END $imports$;
        -- Block accidental source writes through these foreign tables.
        DO $readonly$ DECLARE r RECORD; BEGIN
            FOR r IN SELECT n.nspname,c.relname FROM pg_foreign_table t
                JOIN pg_class c ON c.oid=t.ftrelid JOIN pg_namespace n ON n.oid=c.relnamespace
                JOIN pg_foreign_server s ON s.oid=t.ftserver WHERE s.srvname='music_oltp'
            LOOP
                BEGIN
                    EXECUTE format('ALTER FOREIGN TABLE %I.%I OPTIONS (ADD updatable %L)',r.nspname,r.relname,'false');
                EXCEPTION WHEN duplicate_object THEN
                    EXECUTE format('ALTER FOREIGN TABLE %I.%I OPTIONS (SET updatable %L)',r.nspname,r.relname,'false');
                END;
            END LOOP;
        END $readonly$;
        COMMIT;
    """


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command',choices=['setup','etl','queries'],help='project action')
    parser.add_argument('--source',help='override OLTP database name from .env')
    parser.add_argument('--database',help='override warehouse database name from .env')
    args = parser.parse_args()
    env = os.environ.copy()
    config = ROOT / '.env'
    if config.exists():
        for line in config.read_text(encoding='utf-8-sig').splitlines():
            if line.strip() and not line.lstrip().startswith('#') and '=' in line:
                k,v = line.split('=',1)
                if k.strip().startswith('PG') or k.strip() == 'DWH_DATABASE':
                    env[k.strip()] = v.strip()
    source = args.source or env.get('PGDATABASE','music_store')
    target = args.database or env.get('DWH_DATABASE','music_store_dwh')
    if source == target:
        parser.error('DWH_DATABASE must differ from PGDATABASE')
    env['PGCONNECT_TIMEOUT'] = '10'
    env['PGCLIENTENCODING'] = 'UTF8'
    psql = shutil.which('psql')
    if not psql:
        found = list(Path('C:/Program Files/PostgreSQL').glob('*/bin/psql.exe'))
        if found:
            psql = str(max(found,key=lambda p: tuple(int(x) for x in p.parents[1].name.split('.'))))
    if not psql:
        parser.error('psql not found; put PostgreSQL bin on PATH')

    def run(database, sql=None, filename=None, pretty=False):
        command = [psql,'-X','-w','-q' if pretty else '-qAt','-P','pager=off',
                   '-v','ON_ERROR_STOP=1','-v','VERBOSITY=terse','-d',database]
        command += ['-f',str(ROOT / filename)] if filename else ['-f','-']
        result = subprocess.run(command,input=sql,text=True,encoding='utf-8',
                                cwd=ROOT,env=env,capture_output=True)
        if result.returncode:
            message = result.stderr
            if env.get('PGPASSWORD'):
                message = message.replace(env['PGPASSWORD'],'[redacted]')
            raise RuntimeError(message)
        return result.stdout.strip()

    try:
        if args.command == 'queries':
            print('OLTP analytical queries')
            print(run(source,filename='scripts/05_oltp_queries.sql',pretty=True))
            print('OLAP analytical queries')
            print(run(target,filename='scripts/06_olap_queries.sql',pretty=True))
            return
        if args.command == 'setup':
            password = env.get('PGPASSWORD')
            if not password:
                raise RuntimeError('Set PGPASSWORD in .env for the server-side FDW connection')
            exists = run('postgres',f'SELECT 1 FROM pg_database WHERE datname={literal(source)};')
            if exists != '1':
                run('postgres',f'CREATE DATABASE {identifier(source)};')
            print(f'Creating source objects and loading CSV files into {source}...')
            run(source,filename='scripts/01_oltp_schema.sql')
            run(source,filename='scripts/02_load_oltp.sql')
            exists = run('postgres',f'SELECT 1 FROM pg_database WHERE datname={literal(target)};')
            if exists != '1':
                run('postgres',f'CREATE DATABASE {identifier(target)};')
            source_user = run(source,'SELECT current_user;')
            port = env.get('PGPORT') or run(source,'SHOW port;')
            host = env.get('PGHOST') or 'localhost'
            run(target,foreign_source_sql(source,host,port,source_user,password))
            source_has_olap = run(source,"SELECT to_regnamespace('olap') IS NOT NULL;") == 't'
            target_has_olap = run(target,"SELECT to_regnamespace('olap') IS NOT NULL;") == 't'
            if source_has_olap and not target_has_olap:
                pg_dump = str(Path(psql).with_name('pg_dump.exe' if os.name=='nt' else 'pg_dump'))
                dump = subprocess.run([pg_dump,'-w','--no-owner','--no-privileges',
                                       '--schema=olap','-d',source],env=env,
                                      capture_output=True,text=True,encoding='utf-8')
                if dump.returncode:
                    error = dump.stderr.replace(password,'[redacted]')
                    raise RuntimeError(error)
                run(target,'BEGIN;\n'+dump.stdout+'\nCOMMIT;')
                print('Copied existing olap schema with history and surrogate keys.')
            run(target,filename='scripts/03_olap_schema.sql')
        print(run(target,filename='scripts/04_etl_oltp_to_olap.sql'))
        print(f'Warehouse ready: {target}, schema olap. Use this database in Power BI.')
    except RuntimeError as exc:
        parser.exit(1,f'{exc}\n')


if __name__ == '__main__':
    main()
