SET DEFINE OFF;
SET SERVEROUTPUT ON SIZE 1000000;

CREATE OR REPLACE PROCEDURE check_local_csv_file (
    p_dir_name  IN VARCHAR2 DEFAULT 'JSON_DIR',
    p_file_name IN VARCHAR2 DEFAULT 'heroes_lookup.csv'
) IS
    l_bfile      BFILE;
    l_len        INTEGER;
    l_buffer     RAW(32000);
    l_pos        INTEGER := 1;
    l_amount     INTEGER;
    l_byte       RAW(1);
    l_byte_val   INTEGER;
    l_corruptos  INTEGER := 0;
BEGIN
    -- 1. Apuntamos al archivo en tu disco duro
    l_bfile := BFILENAME(p_dir_name, p_file_name);

    IF DBMS_LOB.FILEEXISTS(l_bfile) = 0 THEN
        DBMS_OUTPUT.PUT_LINE('⚠️ ERROR: El archivo ' || p_file_name || ' no existe en ' || p_dir_name);
        RETURN;
    END IF;

    -- 2. Abrimos en modo solo lectura (seguro, no bloquea ni modifica el archivo)
    DBMS_LOB.FILEOPEN(l_bfile, DBMS_LOB.FILE_READONLY);
    l_len := DBMS_LOB.GETLENGTH(l_bfile);
    
    DBMS_OUTPUT.PUT_LINE('--------------------------------------------------');
    DBMS_OUTPUT.PUT_LINE('🔍 Iniciando escaneo local de ' || l_len || ' bytes...');
    DBMS_OUTPUT.PUT_LINE('--------------------------------------------------');

    -- 3. Escaneamos el archivo por fragmentos de memoria
    WHILE l_pos <= l_len LOOP
        l_amount := LEAST(32000, l_len - l_pos + 1);
        DBMS_LOB.READ(l_bfile, l_amount, l_pos, l_buffer);

        -- Filtro Profundo: Analizamos byte por byte
        FOR i IN 1 .. l_amount LOOP
            l_byte := UTL_RAW.SUBSTR(l_buffer, i, 1);
            l_byte_val := UTL_RAW.CAST_TO_BINARY_INTEGER(l_byte);
            
            -- REGLA 1: Si es 0, es un byte nulo (basura de red)
            IF l_byte_val = 0 THEN
                DBMS_OUTPUT.PUT_LINE('❌ ALERTA: Byte Nulo (00) detectado en la posición ' || (l_pos + i - 1));
                l_corruptos := l_corruptos + 1;
                
            -- REGLA 2: Si es mayor a 127, es un carácter extraño no-ASCII (ß, ¥, ú, Ý, etc.)
            ELSIF l_byte_val > 127 THEN
                DBMS_OUTPUT.PUT_LINE('❌ ALERTA: Carácter extraño (Valor Numérico: ' || l_byte_val || ') en la posición ' || (l_pos + i - 1));
                l_corruptos := l_corruptos + 1;
            END IF;

            -- Por seguridad, si hay demasiada basura, detenemos el escaneo
            IF l_corruptos >= 15 THEN
                DBMS_OUTPUT.PUT_LINE('⚠️ Demasiados errores detectados. Deteniendo el escaneo temprano.');
                DBMS_LOB.FILECLOSE(l_bfile);
                RETURN;
            END IF;
        END LOOP;
        
        l_pos := l_pos + l_amount;
    END LOOP;

    -- 4. Cerramos el archivo y damos el veredicto
    DBMS_LOB.FILECLOSE(l_bfile);
    
    DBMS_OUTPUT.PUT_LINE('--------------------------------------------------');
    IF l_corruptos = 0 THEN
        DBMS_OUTPUT.PUT_LINE('✅ VEREDICTO: El archivo es 100% puro. No hay caracteres extraños.');
    ELSE
        DBMS_OUTPUT.PUT_LINE('⚠️ VEREDICTO: El archivo tiene ' || l_corruptos || ' caracteres corruptos/extraños.');
    END IF;

EXCEPTION
    WHEN OTHERS THEN
        IF DBMS_LOB.FILEISOPEN(l_bfile) = 1 THEN
            DBMS_LOB.FILECLOSE(l_bfile);
        END IF;
        DBMS_OUTPUT.PUT_LINE('⚠️ ERROR CRÍTICO AL LEER: ' || SQLERRM);
END check_local_csv_file;
/
SHOW ERRORS;

EXEC check_local_csv_file;

