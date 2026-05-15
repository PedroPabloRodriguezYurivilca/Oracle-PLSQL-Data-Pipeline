SET DEFINE OFF;
SET SERVEROUTPUT ON SIZE 1000000;

-- =====================================================================
-- 1. FUNCION: DOWNLOADER BINARIO (20 Intentos Internos)
-- =====================================================================
CREATE OR REPLACE FUNCTION fetch_heroes_blob RETURN BLOB IS
    l_req UTL_HTTP.req;
    l_resp UTL_HTTP.resp;
    l_blob BLOB;
    l_raw_chunk RAW(32000);
    l_url VARCHAR2(1000) := 'https://docs.google.com/spreadsheets/d/1qWE9pPezlDJRsaAHXi4Fdvlwppte7Hz_0vbsOrWKt5Q/gviz/tq?tqx=out:csv&sheet=Heroes%20Lookup';
    l_intentos INTEGER := 0;
    l_max_intentos CONSTANT INTEGER := 20;
    l_exito BOOLEAN := FALSE;
BEGIN
    BEGIN
        UTL_HTTP.CLOSE_PERSISTENT_CONNS;
    EXCEPTION
        WHEN OTHERS THEN NULL;
    END;

    WHILE l_intentos < l_max_intentos AND NOT l_exito LOOP
        l_intentos := l_intentos + 1;

        IF l_intentos > 1 THEN
            IF DBMS_LOB.ISTEMPORARY(l_blob) = 1 THEN
                DBMS_LOB.FREETEMPORARY(l_blob);
            END IF;
        END IF;

        DBMS_LOB.CREATETEMPORARY(l_blob, TRUE);

        DBMS_OUTPUT.PUT_LINE('   ...Descargando BINARIO (Intento ' || l_intentos || ' de ' || l_max_intentos || ')...');

        BEGIN
            UTL_HTTP.SET_DETAILED_EXCP_SUPPORT(TRUE);
            UTL_HTTP.SET_WALLET('file:C:\oracle_ssl_wallet', 'Oracle123');

            l_req := UTL_HTTP.BEGIN_REQUEST(l_url, 'GET', 'HTTP/1.1');

            UTL_HTTP.SET_HEADER(l_req, 'User-Agent', 'Mozilla/5.0');
            UTL_HTTP.SET_HEADER(l_req, 'Connection', 'close');

            UTL_HTTP.SET_TRANSFER_TIMEOUT(l_req, 120);

            l_resp := UTL_HTTP.GET_RESPONSE(l_req);

            IF l_resp.status_code = 200 THEN
                BEGIN
                    LOOP
                        UTL_HTTP.READ_RAW(l_resp, l_raw_chunk, 32000);
                        DBMS_LOB.APPEND(l_blob, l_raw_chunk);
                    END LOOP;
                EXCEPTION
                    WHEN UTL_HTTP.END_OF_BODY THEN
                        UTL_HTTP.END_RESPONSE(l_resp);

                    WHEN OTHERS THEN
                        BEGIN
                            UTL_HTTP.END_RESPONSE(l_resp);
                        EXCEPTION
                            WHEN OTHERS THEN NULL;
                        END;

                        RAISE;
                END;

                IF DBMS_LOB.GETLENGTH(l_blob) > 1000 THEN
                    l_exito := TRUE;
                END IF;

            ELSE
                UTL_HTTP.END_RESPONSE(l_resp);

                DBMS_OUTPUT.PUT_LINE(
                    '      Error HTTP: ' || l_resp.status_code
                );
            END IF;

        EXCEPTION
            WHEN OTHERS THEN
                DBMS_OUTPUT.PUT_LINE(
                    '      Fallo red: ' || SQLERRM
                );

                BEGIN
                    UTL_HTTP.END_REQUEST(l_req);
                EXCEPTION
                    WHEN OTHERS THEN NULL;
                END;
        END;

        IF NOT l_exito THEN
            DBMS_LOCK.SLEEP(3);
        END IF;

    END LOOP;

    IF l_exito THEN
        RETURN l_blob;
    ELSE
        RETURN NULL;
    END IF;

END fetch_heroes_blob;
/

SHOW ERRORS;

-- =====================================================================
-- 2. PROCEDIMIENTO: AUDITOR DE INTEGRIDAD
-- =====================================================================
CREATE OR REPLACE PROCEDURE audit_blob_integrity(p_blob BLOB) IS
    l_hex_replacement RAW(3) := HEXTORAW('EFBFBD');
    l_hex_null RAW(1) := HEXTORAW('00');
BEGIN
    IF DBMS_LOB.INSTR(p_blob, l_hex_replacement) > 0 THEN
        RAISE_APPLICATION_ERROR(
            -20009,
            'AUDITORIA FALLIDA: Caracteres corruptos detectados.'
        );
    END IF;

    IF DBMS_LOB.INSTR(p_blob, l_hex_null) > 0 THEN
        RAISE_APPLICATION_ERROR(
            -20009,
            'AUDITORIA FALLIDA: Basura binaria detectada.'
        );
    END IF;

    DBMS_OUTPUT.PUT_LINE(
        '   >> AUDITORIA APROBADA: El archivo en memoria está limpio.'
    );
END audit_blob_integrity;
/

SHOW ERRORS;

-- =====================================================================
-- 3. PROCEDIMIENTO MAIN (20 Intentos Globales)
-- =====================================================================
CREATE OR REPLACE PROCEDURE main IS
    l_blob BLOB;
    l_file UTL_FILE.FILE_TYPE;
    l_buffer RAW(32000);

    l_pos INTEGER;
    l_len INTEGER;
    l_amount INTEGER;

    l_dir_name VARCHAR2(100) := 'JSON_DIR';
    l_filename VARCHAR2(100) := 'heroes_lookup.csv';
    l_real_path VARCHAR2(4000);

    l_global_attempts INTEGER := 0;
    l_max_global_attempts CONSTANT INTEGER := 20;
    l_success BOOLEAN := FALSE;

BEGIN
    BEGIN
        SELECT directory_path
        INTO l_real_path
        FROM all_directories
        WHERE directory_name = l_dir_name;

        DBMS_OUTPUT.PUT_LINE(
            'UBICACION: ' || l_real_path
        );

    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(
                -20003,
                'Directorio no existe.'
            );
    END;

    WHILE l_global_attempts < l_max_global_attempts
          AND NOT l_success LOOP

        l_global_attempts := l_global_attempts + 1;

        DBMS_OUTPUT.PUT_LINE(
            '-----------------------------------------'
        );

        DBMS_OUTPUT.PUT_LINE(
            'INTENTO GLOBAL #' || l_global_attempts ||
            ' de ' || l_max_global_attempts
        );

        BEGIN
            l_blob := fetch_heroes_blob();

            IF l_blob IS NULL
               OR DBMS_LOB.GETLENGTH(l_blob) < 1000 THEN

                RAISE_APPLICATION_ERROR(
                    -20010,
                    'Descarga vacía o fallida.'
                );
            END IF;

            l_len := DBMS_LOB.GETLENGTH(l_blob);

            DBMS_OUTPUT.PUT_LINE(
                '   -> Descargados ' || l_len || ' bytes.'
            );

            audit_blob_integrity(l_blob);

            l_file := UTL_FILE.FOPEN(
                l_dir_name,
                l_filename,
                'WB',
                32767
            );

            l_pos := 1;

            WHILE l_pos <= l_len LOOP

                l_amount := LEAST(
                    32000,
                    l_len - l_pos + 1
                );

                DBMS_LOB.READ(
                    l_blob,
                    l_amount,
                    l_pos,
                    l_buffer
                );

                UTL_FILE.PUT_RAW(
                    l_file,
                    l_buffer,
                    TRUE
                );

                l_pos := l_pos + l_amount;

            END LOOP;

            UTL_FILE.FCLOSE(l_file);

            l_success := TRUE;

        EXCEPTION
            WHEN OTHERS THEN

                DBMS_OUTPUT.PUT_LINE(
                    '   -> FALLO: ' || SQLERRM
                );

                IF UTL_FILE.IS_OPEN(l_file) THEN
                    UTL_FILE.FCLOSE(l_file);
                END IF;

                IF DBMS_LOB.ISTEMPORARY(l_blob) = 1 THEN
                    DBMS_LOB.FREETEMPORARY(l_blob);
                END IF;

                BEGIN
                    UTL_HTTP.CLOSE_PERSISTENT_CONNS;
                EXCEPTION
                    WHEN OTHERS THEN NULL;
                END;

                DBMS_OUTPUT.PUT_LINE(
                    '   -> Esperando 10 segundos para enfriar la red...'
                );

                DBMS_LOCK.SLEEP(10);

        END;

    END LOOP;

    IF l_success THEN

        DBMS_OUTPUT.PUT_LINE(
            '========================================='
        );

        DBMS_OUTPUT.PUT_LINE(
            'EXITO TOTAL: Archivo limpio guardado.'
        );

    ELSE

        RAISE_APPLICATION_ERROR(
            -20000,
            'Fallo tras ' || l_max_global_attempts || ' intentos globales.'
        );

    END IF;

    IF DBMS_LOB.ISTEMPORARY(l_blob) = 1 THEN
        DBMS_LOB.FREETEMPORARY(l_blob);
    END IF;

END main;
/

SHOW ERRORS;

EXEC main;

