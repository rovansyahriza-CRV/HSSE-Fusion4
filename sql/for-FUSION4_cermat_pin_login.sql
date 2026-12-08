-- =====================================================================================
-- for-FUSION4: CEK PIN DIGITAL BADGE UNTUK LOGIN CERMAT (cermat-report.html)
-- >>> JALANKAN DI SUPABASE PROJECT "FUSION4 SMARTGATE" (nhmpwjriextmbotmvvbu) <<<
-- >>> BUKAN di HSSE-Fusion4! <<<
--
-- PIN yang dipakai = PIN pembuka Digital Badge = "karyawanTbl"."DigitalPIN" (6 digit,
-- unik, dibuat otomatis oleh trigger generate_karyawan_digitalpin, terkunci gak bisa
-- diubah). Kalau ada "DigitalPin" (text) lama, itu juga diterima -- sama kayak
-- setlokasi_login.
--
-- Cara kerja:
--   - Browser kirim PIN + id perangkat ke RPC cermat_pin_login().
--   - Server yang mencocokkan PIN (bukan browser). Yang dikembalikan cuma nama &
--     QrCodeId pelapor -- PIN TIDAK pernah dikirim balik ke browser.
--   - Gak ada PIN baru / salinan PIN yang disimpan. Tabel baru cuma nyatet jumlah salah.
--   - Anti tebak-tebakan: salah 5x per perangkat -> dikunci 15 menit; dan kalau total
--     salah dari semua perangkat > 60 dalam 15 menit -> login PIN CERMAT ditutup sementara
--     (QR & scan wajah tetap jalan normal).
--
-- Aman dijalankan ulang (IF NOT EXISTS / CREATE OR REPLACE). Gak mengubah tabel/RPC lama.
-- =====================================================================================

-- 1. Tabel hitung salah PIN (di schema operational, gak bisa dibaca/diubah dari browser)
CREATE TABLE IF NOT EXISTS operational.cermat_pin_attempts (
    attempt_key  text PRIMARY KEY,
    attempts     integer NOT NULL DEFAULT 0,
    window_start timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE operational.cermat_pin_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON operational.cermat_pin_attempts FROM PUBLIC, anon, authenticated;

-- 2. RPC login PIN untuk CERMAT
CREATE OR REPLACE FUNCTION public.cermat_pin_login(p_pin text, p_device text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_device   text := 'dev:' || left(COALESCE(NULLIF(btrim(p_device), ''), 'unknown'), 64);
    v_pin      text := btrim(COALESCE(p_pin, ''));
    v_attempts integer;
    v_global   integer;
    v_qr       text;
    v_nama     text;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended('cermat-pin', 0));
    DELETE FROM operational.cermat_pin_attempts WHERE window_start < now() - interval '15 minutes';

    SELECT attempts INTO v_attempts FROM operational.cermat_pin_attempts WHERE attempt_key = v_device;
    IF COALESCE(v_attempts, 0) >= 5 THEN
        RETURN jsonb_build_object('status', 'LOCKED',
            'message', 'Salah PIN 5x. Input PIN dikunci 15 menit -- pakai Scan QR Code / Scan Wajah dulu.');
    END IF;

    SELECT COALESCE(sum(attempts), 0) INTO v_global
    FROM operational.cermat_pin_attempts WHERE attempt_key LIKE 'dev:%';
    IF v_global >= 60 THEN
        RETURN jsonb_build_object('status', 'LOCKED',
            'message', 'Input PIN sementara ditutup (terlalu banyak percobaan salah). Pakai Scan QR Code / Scan Wajah.');
    END IF;

    IF v_pin ~ '^[0-9]{4,8}$' THEN
        SELECT k."QrCodeId", k."NamaPersonnel"
        INTO v_qr, v_nama
        FROM public."karyawanTbl" k
        WHERE (k."DigitalPIN" = v_pin::bigint OR btrim(k."DigitalPin") = v_pin)
          AND COALESCE(k."IsActive", true)
          AND NULLIF(btrim(k."QrCodeId"), '') IS NOT NULL
        LIMIT 1;
    END IF;

    IF v_qr IS NULL THEN
        INSERT INTO operational.cermat_pin_attempts (attempt_key, attempts, window_start)
        VALUES (v_device, 1, now())
        ON CONFLICT (attempt_key) DO UPDATE
            SET attempts = operational.cermat_pin_attempts.attempts + 1
        RETURNING attempts INTO v_attempts;
        RETURN jsonb_build_object('status', 'INVALID', 'message', 'PIN salah.',
            'sisa', GREATEST(5 - v_attempts, 0));
    END IF;

    DELETE FROM operational.cermat_pin_attempts WHERE attempt_key = v_device;

    RETURN jsonb_build_object(
        'status',   'OK',
        'qrCodeId', UPPER(btrim(v_qr)),
        'nama',     COALESCE(v_nama, v_qr)
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.cermat_pin_login(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cermat_pin_login(text, text) TO anon, authenticated;

-- 3. Cek (opsional): harus balik status INVALID, bukan error.
-- SELECT public.cermat_pin_login('000000', 'tes-sql-editor');
-- DELETE FROM operational.cermat_pin_attempts WHERE attempt_key = 'dev:tes-sql-editor';
