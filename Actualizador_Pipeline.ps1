# =========================================================================
# FASE 1: DESCARGA Y LIMPIEZA DEL JSON (SISTEMA OPERATIVO)
# =========================================================================
Write-Host "Iniciando proceso de actualización de datos..." -ForegroundColor Cyan
Write-Host "1. Descargando la última versión desde Google Sheets..." -ForegroundColor Yellow

$url = "https://docs.google.com/spreadsheets/d/1qWE9pPezlDJRsaAHXi4Fdvlwppte7Hz_0vbsOrWKt5Q/gviz/tq?tqx=out:json&sheet=Heroes%20Lookup"
$response = Invoke-WebRequest -Uri $url

# Limpiamos el texto para dejar un JSON puro
$cleanJson = $response.Content -replace '^/\*O_o\*/[\s\S]*?google\.visualization\.Query\.setResponse\(', '' -replace '\);$', ''

# Guardamos y SOBRESCRIBIMOS el archivo anterior con codificación UTF-8
$jsonPath = "C:\Users\Usuario\heroes_lookup.json"
$cleanJson | Out-File -FilePath $jsonPath -Encoding utf8 -Force

Write-Host "✅ Archivo JSON descargado y actualizado en el disco." -ForegroundColor Green


# =========================================================================
# FASE 2: EJECUCIÓN DEL MOTOR DE BASE DE DATOS (ORACLE PL/SQL)
# =========================================================================
Write-Host "2. Inyectando datos en la base de datos Oracle..." -ForegroundColor Yellow

# Creamos un bloque de texto grande (Here-String) con tu script PL/SQL exacto
$sqlScript = @"
SET DEFINE OFF;
SET SERVEROUTPUT ON SIZE 1000000;

DECLARE
    l_bfile      BFILE;
    l_clob       CLOB;
    l_dest_off   INTEGER := 1;
    l_src_off    INTEGER := 1;
    l_lang_ctx   INTEGER := DBMS_LOB.DEFAULT_LANG_CTX;
    l_warning    INTEGER;
    l_json_doc   JSON_OBJECT_T;
    l_table_obj  JSON_OBJECT_T;
    l_cols_arr   JSON_ARRAY_T;
    l_col_item   JSON_OBJECT_T;
    l_table_name VARCHAR2(30) := 'HEROES_DATA';
    l_col_label  VARCHAR2(4000);
    l_col_name   VARCHAR2(30);
    l_col_type   VARCHAR2(30);
    l_ora_type   VARCHAR2(30);
    l_ddl        CLOB;
    l_insert_sql CLOB;
    l_ins_cols   CLOB;
    l_json_cols  CLOB;
    l_count      INTEGER;
    TYPE t_str_array IS TABLE OF VARCHAR2(100) INDEX BY PLS_INTEGER;
    l_col_names  t_str_array;
    l_col_types  t_str_array;
BEGIN
    DBMS_OUTPUT.PUT_LINE('==================================================');
    DBMS_OUTPUT.PUT_LINE('🚀 INICIANDO PARSEO JSON Y BULK INSERT OPTIMIZADO');
    DBMS_OUTPUT.PUT_LINE('==================================================');

    DBMS_LOB.CREATETEMPORARY(l_clob, TRUE);
    l_bfile := BFILENAME('JSON_DIR', 'heroes_lookup.json');

    IF DBMS_LOB.FILEEXISTS(l_bfile) = 0 THEN
        DBMS_OUTPUT.PUT_LINE('❌ ERROR: El archivo heroes_lookup.json no existe en JSON_DIR.');
        RETURN;
    END IF;

    DBMS_LOB.FILEOPEN(l_bfile, DBMS_LOB.FILE_READONLY);
    DBMS_LOB.LOADCLOBFROMFILE(l_clob, l_bfile, DBMS_LOB.LOBMAXSIZE, l_dest_off, l_src_off, NLS_CHARSET_ID('AL32UTF8'), l_lang_ctx, l_warning);
    DBMS_LOB.FILECLOSE(l_bfile);

    l_json_doc := JSON_OBJECT_T.parse(l_clob);
    l_table_obj := l_json_doc.get_Object('table');
    l_cols_arr := l_table_obj.get_Array('cols');

    l_ddl := 'CREATE TABLE ' || l_table_name || ' (' || CHR(10);
    
    FOR i IN 0 .. l_cols_arr.get_size - 1 LOOP
        l_col_item := JSON_OBJECT_T(l_cols_arr.get(i));
        l_col_label := l_col_item.get_String('label');
        IF l_col_label IS NULL THEN l_col_label := 'COLUMNA_' || (i+1); END IF;
        
        l_col_name := UPPER(REGEXP_REPLACE(l_col_label, '[^a-zA-Z0-9]', '_'));
        IF REGEXP_LIKE(SUBSTR(l_col_name, 1, 1), '^[0-9]') THEN l_col_name := 'C_' || l_col_name; END IF;
        l_col_name := SUBSTR(l_col_name, 1, 30);

        l_col_type := l_col_item.get_String('type');
        IF l_col_type = 'number' THEN l_ora_type := 'NUMBER';
        ELSIF l_col_type = 'boolean' THEN l_ora_type := 'VARCHAR2(10)';
        ELSE l_ora_type := 'VARCHAR2(4000)'; END IF;

        l_col_names(i) := l_col_name;
        l_col_types(i) := l_col_type;

        l_ddl := l_ddl || '    ' || l_col_name || ' ' || l_ora_type;
        l_ins_cols := l_ins_cols || l_col_name;
        l_json_cols := l_json_cols || l_col_name || ' ' || l_ora_type || ' PATH ''$.c[' || i || '].v''';

        IF i < l_cols_arr.get_size - 1 THEN 
            l_ddl := l_ddl || ',' || CHR(10); 
            l_ins_cols := l_ins_cols || ', ';
            l_json_cols := l_json_cols || ',' || CHR(10);
        END IF;
    END LOOP;
    l_ddl := l_ddl || CHR(10) || ')';

    SELECT COUNT(*) INTO l_count FROM user_tables WHERE table_name = l_table_name;
    IF l_count = 0 THEN
        EXECUTE IMMEDIATE TO_CHAR(l_ddl);
    ELSE
        FOR i IN 0 .. l_col_names.count - 1 LOOP
            SELECT COUNT(*) INTO l_count FROM user_tab_columns WHERE table_name = l_table_name AND column_name = l_col_names(i);
            IF l_count = 0 THEN
                IF l_col_types(i) = 'number' THEN l_ora_type := 'NUMBER'; ELSE l_ora_type := 'VARCHAR2(4000)'; END IF;
                EXECUTE IMMEDIATE 'ALTER TABLE ' || l_table_name || ' ADD ' || l_col_names(i) || ' ' || l_ora_type;
            END IF;
        END LOOP;
    END IF;

    EXECUTE IMMEDIATE 'TRUNCATE TABLE ' || l_table_name;
    
    l_insert_sql := 'INSERT INTO ' || l_table_name || ' (' || l_ins_cols || ') ' ||
                    'SELECT * FROM JSON_TABLE(:doc, ''$.table.rows[*]'' COLUMNS (' || l_json_cols || '))';
    
    EXECUTE IMMEDIATE TO_CHAR(l_insert_sql) USING l_clob;
    l_count := SQL%ROWCOUNT;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('🎉 ¡ÉXITO! Se insertaron ' || l_count || ' filas desde el nuevo archivo de Google Sheets.');

    IF DBMS_LOB.ISTEMPORARY(l_clob) = 1 THEN DBMS_LOB.FREETEMPORARY(l_clob); END IF;

EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('❌ ERROR CRÍTICO AL PROCESAR JSON: ' || SQLERRM);
        ROLLBACK;
        IF DBMS_LOB.ISTEMPORARY(l_clob) = 1 THEN DBMS_LOB.FREETEMPORARY(l_clob); END IF;
END;
/
EXIT;
"@

# Pasamos todo el bloque PL/SQL a sqlplus usando un pipeline ("|")
$sqlScript | sqlplus -S "/ as sysdba"

Write-Host "✅ Proceso Finalizado. Tu base de datos Oracle ahora contiene la información más reciente." -ForegroundColor Green

