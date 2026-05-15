SET DEFINE OFF;
SET SERVEROUTPUT ON SIZE 1000000;

DECLARE
    -- =========================================================================
    -- CONFIGURACIÓN DE ORQUESTACIÓN
    -- =========================================================================
    l_max_intentos CONSTANT INTEGER := 10; -- Aumentado a 10 intentos globales
    l_intento      INTEGER := 1;
    l_es_valido    BOOLEAN := FALSE;
    
    l_dir_name     VARCHAR2(100) := 'JSON_DIR';
    l_base_file    VARCHAR2(100) := 'heroes_lookup'; 
    l_file_name    VARCHAR2(100);
    l_blob_main    BLOB;

    -- =========================================================================
    -- PROCEDIMIENTO 1: LÓGICA DE DESCARGA
    -- =========================================================================
    FUNCTION fetch_heroes_blob RETURN BLOB IS
        l_req UTL_HTTP.req;
        l_resp UTL_HTTP.resp;
        l_blob BLOB;
        l_raw_chunk RAW(32000);
        l_url VARCHAR2(1000) := 'https://docs.google.com/spreadsheets/d/1qWE9pPezlDJRsaAHXi4Fdvlwppte7Hz_0vbsOrWKt5Q/gviz/tq?tqx=out:csv&sheet=Heroes%20Lookup';
        l_intentos INTEGER := 0;
        l_max_intentos CONSTANT INTEGER := 20;
        l_exito BOOLEAN := FALSE;
    BEGIN
        BEGIN UTL_HTTP.CLOSE_PERSISTENT_CONNS; EXCEPTION WHEN OTHERS THEN NULL; END;

        WHILE l_intentos < l_max_intentos AND NOT l_exito LOOP
            l_intentos := l_intentos + 1;

            IF l_intentos > 1 AND DBMS_LOB.ISTEMPORARY(l_blob) = 1 THEN
                DBMS_LOB.FREETEMPORARY(l_blob);
            END IF;

            DBMS_LOB.CREATETEMPORARY(l_blob, TRUE);
            DBMS_OUTPUT.PUT_LINE('   ...Descargando de la red (Intento interno ' || l_intentos || ' de ' || l_max_intentos || ')...');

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
                            BEGIN UTL_HTTP.END_RESPONSE(l_resp); EXCEPTION WHEN OTHERS THEN NULL; END;
                            RAISE;
                    END;

                    IF DBMS_LOB.GETLENGTH(l_blob) > 1000 THEN
                        l_exito := TRUE;
                    END IF;
                ELSE
                    UTL_HTTP.END_RESPONSE(l_resp);
                    DBMS_OUTPUT.PUT_LINE('      Error HTTP: ' || l_resp.status_code);
                END IF;

            EXCEPTION
                WHEN OTHERS THEN
                    BEGIN UTL_HTTP.END_REQUEST(l_req); EXCEPTION WHEN OTHERS THEN NULL; END;
            END;

            IF NOT l_exito THEN
                DBMS_LOCK.SLEEP(3);
            END IF;
        END LOOP;

        IF l_exito THEN RETURN l_blob; ELSE RETURN NULL; END IF;
    END fetch_heroes_blob;

    -- =========================================================================
    -- PROCEDIMIENTO 1.1: GUARDADO SEGURO A DISCO 
    -- =========================================================================
    PROCEDURE guardar_archivo_local(p_blob BLOB) IS
        l_file   UTL_FILE.FILE_TYPE;
        l_buffer RAW(32000);
        l_pos    INTEGER := 1;
        l_len    INTEGER;
        l_amount INTEGER;
    BEGIN
        l_len := DBMS_LOB.GETLENGTH(p_blob);
        DBMS_OUTPUT.PUT_LINE('   -> Escribiendo ' || l_len || ' bytes en el archivo: ' || l_file_name);
        
        UTL_FILE.FCLOSE_ALL;
        DBMS_LOCK.SLEEP(1);
        
        l_file := UTL_FILE.FOPEN(l_dir_name, l_file_name, 'WB', 32767);
        
        WHILE l_pos <= l_len LOOP
            l_amount := LEAST(32000, l_len - l_pos + 1);
            DBMS_LOB.READ(p_blob, l_amount, l_pos, l_buffer);
            UTL_FILE.PUT_RAW(l_file, l_buffer, TRUE);
            l_pos := l_pos + l_amount;
        END LOOP;
        
        UTL_FILE.FCLOSE(l_file);
    EXCEPTION
        WHEN OTHERS THEN
            IF UTL_FILE.IS_OPEN(l_file) THEN UTL_FILE.FCLOSE(l_file); END IF;
            RAISE;
    END guardar_archivo_local;

    -- =========================================================================
    -- PROCEDIMIENTO 2: LÓGICA DE AUDITORÍA LOCAL
    -- =========================================================================
    FUNCTION auditar_archivo RETURN BOOLEAN IS
        l_bfile      BFILE;
        l_len        INTEGER;
        l_buffer     RAW(32000);
        l_pos        INTEGER := 1;
        l_amount     INTEGER;
        l_byte       RAW(1);
        l_byte_val   INTEGER;
        l_corruptos  INTEGER := 0;
    BEGIN
        l_bfile := BFILENAME(l_dir_name, l_file_name);

        IF DBMS_LOB.FILEEXISTS(l_bfile) = 0 THEN
            DBMS_OUTPUT.PUT_LINE('   ⚠️ ERROR: El archivo no existe para ser auditado.');
            RETURN FALSE;
        END IF;

        DBMS_LOB.FILEOPEN(l_bfile, DBMS_LOB.FILE_READONLY);
        l_len := DBMS_LOB.GETLENGTH(l_bfile);
        
        DBMS_OUTPUT.PUT_LINE('   🔍 Auditando ' || l_len || ' bytes en el disco duro...');

        WHILE l_pos <= l_len LOOP
            l_amount := LEAST(32000, l_len - l_pos + 1);
            DBMS_LOB.READ(l_bfile, l_amount, l_pos, l_buffer);

            FOR i IN 1 .. l_amount LOOP
                l_byte := UTL_RAW.SUBSTR(l_buffer, i, 1);
                l_byte_val := UTL_RAW.CAST_TO_BINARY_INTEGER(l_byte);
                
                IF l_byte_val = 0 THEN
                    DBMS_OUTPUT.PUT_LINE('   ❌ ALERTA: Byte Nulo (00) detectado en la posición ' || (l_pos + i - 1));
                    l_corruptos := l_corruptos + 1;
                ELSIF l_byte_val > 127 THEN
                    DBMS_OUTPUT.PUT_LINE('   ❌ ALERTA: Carácter extraño (' || l_byte_val || ') en la posición ' || (l_pos + i - 1));
                    l_corruptos := l_corruptos + 1;
                END IF;

                -- Cortamos en el 5to error para ser más rápidos
                IF l_corruptos >= 5 THEN
                    DBMS_OUTPUT.PUT_LINE('   ⚠️ Archivo corrupto. Abortando auditoría para ahorrar tiempo.');
                    DBMS_LOB.FILECLOSE(l_bfile);
                    RETURN FALSE;
                END IF;
            END LOOP;
            l_pos := l_pos + l_amount;
        END LOOP;

        DBMS_LOB.FILECLOSE(l_bfile);
        
        IF l_corruptos = 0 THEN RETURN TRUE; ELSE RETURN FALSE; END IF;
        
    EXCEPTION
        WHEN OTHERS THEN
            IF DBMS_LOB.FILEISOPEN(l_bfile) = 1 THEN DBMS_LOB.FILECLOSE(l_bfile); END IF;
            DBMS_OUTPUT.PUT_LINE('   ⚠️ ERROR DE LECTURA DE DISCO: ' || SQLERRM);
            RETURN FALSE;
    END auditar_archivo;

-- =========================================================================
-- ORQUESTADOR PRINCIPAL
-- =========================================================================
BEGIN
    DBMS_OUTPUT.PUT_LINE('==================================================');
    DBMS_OUTPUT.PUT_LINE('🚀 INICIANDO DESCARGA Y AUDITORÍA (MÁX '|| l_max_intentos ||' INTENTOS)');
    DBMS_OUTPUT.PUT_LINE('==================================================');

    WHILE l_intento <= l_max_intentos AND NOT l_es_valido LOOP
        DBMS_OUTPUT.PUT_LINE('▶️ INTENTO GLOBAL #' || l_intento || ' DE ' || l_max_intentos);
        
        l_file_name := l_base_file || '_' || l_intento || '.csv';
        
        BEGIN
            l_blob_main := fetch_heroes_blob();

            IF l_blob_main IS NOT NULL AND DBMS_LOB.GETLENGTH(l_blob_main) > 1000 THEN
                guardar_archivo_local(l_blob_main);
                
                IF DBMS_LOB.ISTEMPORARY(l_blob_main) = 1 THEN
                    DBMS_LOB.FREETEMPORARY(l_blob_main);
                END IF;

                l_es_valido := auditar_archivo();
                
                IF l_es_valido THEN
                    DBMS_OUTPUT.PUT_LINE('   ✅ ÉXITO: El archivo local pasó la auditoría y es 100% puro.');
                ELSE
                    DBMS_OUTPUT.PUT_LINE('   ⚠️ ADVERTENCIA: El archivo falló la auditoría.');
                END IF;

            ELSE
                DBMS_OUTPUT.PUT_LINE('   ⚠️ ADVERTENCIA: La descarga de la red falló completamente.');
            END IF;

        EXCEPTION
            WHEN OTHERS THEN
                DBMS_OUTPUT.PUT_LINE('   ⚠️ FALLO INESPERADO EN EL INTENTO GLOBAL: ' || SQLERRM);
                UTL_FILE.FCLOSE_ALL;
        END;

        IF NOT l_es_valido AND l_intento < l_max_intentos THEN
            DBMS_OUTPUT.PUT_LINE('🔄 Enfriando red por 10 segundos antes del próximo intento...');
            DBMS_OUTPUT.PUT_LINE('--------------------------------------------------');
            DBMS_LOCK.SLEEP(10); -- Tiempo de enfriamiento aumentado a 10s
        END IF;

        l_intento := l_intento + 1;
    END LOOP;

    DBMS_OUTPUT.PUT_LINE('==================================================');
    IF l_es_valido THEN
        DBMS_OUTPUT.PUT_LINE('🎉 PROCESO COMPLETADO CON ÉXITO: El archivo final validado es -> ' || l_file_name);
    ELSE
        DBMS_OUTPUT.PUT_LINE('❌ ERROR FATAL: Se agotaron los ' || l_max_intentos || ' intentos y no se logró un archivo puro.');
    END IF;
END;
/

