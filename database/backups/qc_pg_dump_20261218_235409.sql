--
-- PostgreSQL database dump
--

-- Dumped from database version 16.4
-- Dumped by pg_dump version 16.4

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: process_audit_log(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.process_audit_log() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_user_id bigint;
    v_reason text;
    v_old_json jsonb := NULL;
    v_new_json jsonb := NULL;
    v_changed_fields text[] := ARRAY[]::text[];
    v_record_keys jsonb := '{}'::jsonb;
    v_row record;
    v_pk_col text;
    v_pk_data_type text;
    v_pk_val bigint;
    v_pk_count int := 0;
BEGIN
    -- Extract session settings passed from backend API transaction
    v_user_id := NULLIF(current_setting('app.current_user_id', true), '')::bigint;
    v_reason := NULLIF(current_setting('app.reason_for_change', true), '');

    -- Enforce User Attribution (21 CFR Part 11 Requirement)
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Audit Enforcement Error: Session variable "app.current_user_id" must be set prior to modifying data.';
    END IF;

    -- Enforce Reason for Change on UPDATE or DELETE
    IF (TG_OP IN ('UPDATE', 'DELETE')) AND (v_reason IS NULL OR trim(v_reason) = '') THEN
        RAISE EXCEPTION 'Audit Enforcement Error: A non-empty "app.reason_for_change" is required for UPDATE or DELETE operations.';
    END IF;

    -- Capture JSON Snapshots
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_old_json := to_jsonb(OLD);
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        v_new_json := to_jsonb(NEW);
    END IF;

    -- Determine modified column names on UPDATE
    IF TG_OP = 'UPDATE' THEN
        SELECT array_agg(key) INTO v_changed_fields
        FROM jsonb_each(v_old_json)
        WHERE v_old_json -> key IS DISTINCT FROM v_new_json -> key;
    END IF;

    -- Resolve row record
    v_row := COALESCE(NEW, OLD);

    -- Dynamically discover primary key columns and enforce integer/bigint types
    FOR v_pk_col, v_pk_data_type IN 
        SELECT kcu.column_name, c.data_type
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu 
          ON tc.constraint_name = kcu.constraint_name 
         AND tc.table_schema = kcu.table_schema
        JOIN information_schema.columns c
          ON c.table_schema = tc.table_schema
         AND c.table_name = tc.table_name
         AND c.column_name = kcu.column_name
        WHERE tc.table_schema = TG_TABLE_SCHEMA 
          AND tc.table_name = TG_TABLE_NAME 
          AND tc.constraint_type = 'PRIMARY KEY'
        ORDER BY kcu.ordinal_position
    LOOP
        v_pk_count := v_pk_count + 1;

        -- Enforce integer/bigint primary key types
        IF v_pk_data_type NOT IN ('integer', 'bigint', 'smallint') THEN
            RAISE EXCEPTION 'Audit Configuration Error: Table "%" primary key column "%" has data type "%". Audit requires integer/bigint primary keys.', 
                TG_TABLE_NAME, v_pk_col, v_pk_data_type;
        END IF;

        -- Extract primary key value
        EXECUTE format('SELECT ($1.%I)::bigint', v_pk_col) USING v_row INTO v_pk_val;
        v_record_keys := jsonb_set(v_record_keys, ARRAY[v_pk_col], to_jsonb(v_pk_val));
    END LOOP;

    -- If no primary key constraint exists on the table, raise an error
    IF v_pk_count = 0 THEN
        RAISE EXCEPTION 'Audit Configuration Error: Table "%" has no primary key constraint. Audit is not applicable.', TG_TABLE_NAME;
    END IF;

    -- Persist record to audit_logs table
    INSERT INTO public.audit_logs (
        table_name,
        record_keys,
        action,
        old_data,
        new_data,
        changed_fields,
        user_id,
        reason_for_change,
        client_ip
    ) VALUES (
        TG_TABLE_NAME,
        v_record_keys,
        TG_OP,
        v_old_json,
        v_new_json,
        v_changed_fields,
        v_user_id,
        v_reason,
        NULLIF(current_setting('app.client_ip', true), '')
    );

    RETURN COALESCE(NEW, OLD);
END;
$_$;


ALTER FUNCTION public.process_audit_log() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.audit_logs (
    id bigint NOT NULL,
    table_name character varying(100) NOT NULL,
    record_keys jsonb,
    action character varying(10) NOT NULL,
    old_data jsonb,
    new_data jsonb,
    changed_fields text[],
    user_id bigint NOT NULL,
    reason_for_change text,
    "timestamp" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    client_ip character varying(45)
);


ALTER TABLE public.audit_logs OWNER TO postgres;

--
-- Name: TABLE audit_logs; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.audit_logs IS 'GxP and 21 CFR Part 11 compliant audit trail log table. Automatically populated via the PostgreSQL trigger function ''process_audit_log()'' whenever INSERT, UPDATE, or DELETE operations occur on critical quality tables (certificates, certificate_tests, forms, form_params, measurements, measurement_params, measurement_tests, reports, report_tests, specs, spec_tests). Application user context and justification are injected into PostgreSQL session variables (''app.current_user_id'' and ''app.reason_for_change'') by the server DbCommandInterceptor ''AuditSessionDbCommandInterceptor''.';


--
-- Name: COLUMN audit_logs.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.id IS 'Primary key. Unique synthetic 64-bit integer identifier for each audit trail entry.';


--
-- Name: COLUMN audit_logs.table_name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.table_name IS 'Name of the database table where the DML modification took place (e.g., ''measurements'', ''forms'', ''specs''). Populated automatically by the trigger via TG_TABLE_NAME.';


--
-- Name: COLUMN audit_logs.record_keys; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.record_keys IS 'JSONB object capturing the primary key column names and values of the audited record (e.g., {"id": 105} or composite keys like {"form_id": 2, "test_id": 14, "idx": 0}). Enables exact historical row tracking.';


--
-- Name: COLUMN audit_logs.action; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.action IS 'DML operation type performed on the record: ''INSERT'', ''UPDATE'', or ''DELETE''. Populated via TG_OP in the audit trigger.';


--
-- Name: COLUMN audit_logs.old_data; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.old_data IS 'JSONB snapshot of the entire table row before the change occurred. Set to NULL for INSERT actions; contains pre-modification state for UPDATE and DELETE actions.';


--
-- Name: COLUMN audit_logs.new_data; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.new_data IS 'JSONB snapshot of the entire table row after the change occurred. Set to NULL for DELETE actions; contains post-modification state for INSERT and UPDATE actions.';


--
-- Name: COLUMN audit_logs.changed_fields; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.changed_fields IS 'PostgreSQL text array (TEXT[]) listing the column names whose values were modified during an UPDATE operation. Allows rapid filtering and visual highlighting of specific edited fields in the audit viewer (AuditLogsTable.tsx).';


--
-- Name: COLUMN audit_logs.user_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.user_id IS 'Foreign key referencing public.users(id). Identifies the laboratory analyst or QC supervisor who executed the transaction. Sourced from the transaction session variable ''app.current_user_id'' set by AuditSessionDbCommandInterceptor.';


--
-- Name: COLUMN audit_logs.reason_for_change; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.reason_for_change IS 'Mandatory user-supplied justification for the modification. Captured in the UI via modal dialogs (e.g. CommentDialog) and transferred into PostgreSQL via the session variable ''app.reason_for_change'' to ensure compliance with 21 CFR Part 11 requirements.';


--
-- Name: COLUMN audit_logs."timestamp"; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs."timestamp" IS 'Timestamp with time zone indicating the exact database transaction time when the audit entry was written. Defaults to clock_timestamp() to capture accurate wall-clock execution time.';


--
-- Name: COLUMN audit_logs.client_ip; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.audit_logs.client_ip IS 'Network IP address (IPv4 or IPv6, up to 45 characters) of the client machine that initiated the API request. Captured by ASP.NET Core HttpContextAccessor and recorded for forensic cybersecurity and compliance traceability.';


--
-- Name: audit_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.audit_logs ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.audit_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: categories; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.categories (
    id bigint NOT NULL,
    name character varying(50) NOT NULL,
    code character varying(5) NOT NULL,
    description text,
    date_created timestamp with time zone NOT NULL,
    is_obsolete boolean DEFAULT false NOT NULL,
    date_obsolete timestamp with time zone,
    comments_obsolete text
);


ALTER TABLE public.categories OWNER TO postgres;

--
-- Name: TABLE categories; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.categories IS 'Master classification table grouping materials and products into logical families (e.g., ''Finished Products'', ''Active Pharmaceutical Ingredients'', ''Excipients'', ''Solvents''). Used for organizing catalog items and driving ad-hoc Category Verification sample receptions.';


--
-- Name: COLUMN categories.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.id IS 'Primary key. Unique 64-bit integer identifier for the category.';


--
-- Name: COLUMN categories.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.name IS 'Unique name of the material category (3 to 50 characters). Validated for uniqueness on blur in CategoryDialog.tsx.';


--
-- Name: COLUMN categories.code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.code IS 'Unique 2 to 5 character uppercase alphanumeric classification code (regex /^[A-Z][A-Z0-9]*$/). Validated for uniqueness on the client and server.';


--
-- Name: COLUMN categories.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.description IS 'Optional extended description of the category scope and materials covered.';


--
-- Name: COLUMN categories.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.date_created IS 'Timestamp with time zone when the category was established.';


--
-- Name: COLUMN categories.is_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.is_obsolete IS 'Soft-deletion flag. When true, prevents the category from being selected in new material definitions or category verification receptions while preserving historical records.';


--
-- Name: COLUMN categories.date_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.date_obsolete IS 'Timestamp with time zone when the category was retired. Cleared to NULL if reactivated.';


--
-- Name: COLUMN categories.comments_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.categories.comments_obsolete IS 'Documented reason recorded when retiring the category. Cleared to NULL if reactivated.';


--
-- Name: categories_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.categories ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: category_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.category_tests (
    category_id bigint NOT NULL,
    test_id bigint NOT NULL
);


ALTER TABLE public.category_tests OWNER TO postgres;

--
-- Name: TABLE category_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.category_tests IS 'Many-to-many junction table associating laboratory test definitions with material categories. Defines the standard battery of tests applicable to an entire category. When creating a Category Verification sample reception (CategoryVerificationDialog.tsx), selecting a category dynamically pre-populates the list of available tests from this table.';


--
-- Name: COLUMN category_tests.category_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.category_tests.category_id IS 'Primary key and foreign key referencing public.categories(id). The material category receiving the test assignment.';


--
-- Name: COLUMN category_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.category_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test assigned to the category.';


--
-- Name: certificate_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.certificate_tests (
    certificate_id bigint NOT NULL,
    report_id bigint NOT NULL,
    measurement_id bigint NOT NULL,
    test_id bigint NOT NULL,
    idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    uncertainty_value numeric,
    coverage_factor_k numeric,
    is_conforming_spec boolean DEFAULT false NOT NULL,
    is_conforming_uncertainty boolean DEFAULT true NOT NULL,
    note_spec character varying(25) NOT NULL,
    test_count integer DEFAULT 0 NOT NULL
);


ALTER TABLE public.certificate_tests OWNER TO postgres;

--
-- Name: TABLE certificate_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.certificate_tests IS 'Line-item analytical test evaluations displayed on the Quality Certificate / Certificate of Analysis (COA). Contains evaluated test results, expanded uncertainty values, individual specification compliance flags (is_conforming_spec), guard-band compliance flags (is_conforming_uncertainty), and snapshots of specification limits (note_spec).';


--
-- Name: COLUMN certificate_tests.certificate_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.certificate_id IS 'Primary key and foreign key referencing public.certificates(id). The parent quality certificate.';


--
-- Name: COLUMN certificate_tests.report_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.report_id IS 'Primary key and foreign key referencing public.reports(id). The source test report providing the data.';


--
-- Name: COLUMN certificate_tests.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The raw measurement session.';


--
-- Name: COLUMN certificate_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test evaluated.';


--
-- Name: COLUMN certificate_tests.idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.idx IS 'Primary key. Determination index (0 for scalar, 0..N for replicated arrays).';


--
-- Name: COLUMN certificate_tests.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.value IS 'Certified analytical test result value.';


--
-- Name: COLUMN certificate_tests.uncertainty_value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.uncertainty_value IS 'Expanded measurement uncertainty U associated with the certified result.';


--
-- Name: COLUMN certificate_tests.coverage_factor_k; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.coverage_factor_k IS 'Coverage factor k (typically 2.0) applied to the uncertainty estimate.';


--
-- Name: COLUMN certificate_tests.is_conforming_spec; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.is_conforming_spec IS 'Boolean flag. Evaluated by executing the specification condition formula (spec_tests.condition) against the measured value. True if value meets specification limits; false otherwise.';


--
-- Name: COLUMN certificate_tests.is_conforming_uncertainty; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.is_conforming_uncertainty IS 'Boolean flag. Evaluated by checking whether both [value - uncertainty_value] AND [value + uncertainty_value] satisfy the specification condition formula. Enforces ILAC-G8 guard-banding rules for ISO/IEC 17025 accredited reporting.';


--
-- Name: COLUMN certificate_tests.note_spec; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.note_spec IS 'Historical snapshot text of the specification acceptance criteria in effect at the time of certification (maximum 25 characters, e.g., ''>= 98.0%'', ''Clear liquid''). Preserves exact historical limits regardless of future spec revisions.';


--
-- Name: COLUMN certificate_tests.test_count; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificate_tests.test_count IS 'Integer count of determinations or replicates performed to establish this result (defaults to 0).';


--
-- Name: certificates; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.certificates (
    id bigint NOT NULL,
    control_code_id bigint NOT NULL,
    spec_id bigint NOT NULL,
    is_conforming_spec boolean DEFAULT false NOT NULL,
    is_conforming_uncertainty boolean DEFAULT true NOT NULL,
    is_submitted boolean DEFAULT false NOT NULL,
    user_submitted_id bigint,
    date_submitted timestamp with time zone,
    comments_submitted text,
    certificate_replaced_id bigint,
    is_cancelled boolean DEFAULT false NOT NULL,
    user_cancelled_id bigint,
    date_cancelled timestamp with time zone,
    comments_cancelled text
);


ALTER TABLE public.certificates OWNER TO postgres;

--
-- Name: TABLE certificates; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.certificates IS 'Official Quality Certificates / Certificates of Analysis (COA) issued for a manufactured batch or raw material lot (control_code_id). Evaluates laboratory test results against the active specification (spec_id). Computes both direct specification conformance and uncertainty guard-band conformance (ISO/IEC 17025 / ILAC-G8). Enforces 21 CFR Part 11 digital signatures on approval.';


--
-- Name: COLUMN certificates.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.id IS 'Primary key. Unique 64-bit integer identifier for the quality certificate.';


--
-- Name: COLUMN certificates.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.control_code_id IS 'Foreign key referencing public.control_codes(id). The batch or inventory lot covered by this certificate.';


--
-- Name: COLUMN certificates.spec_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.spec_id IS 'Foreign key referencing public.specs(id). The active specification used to evaluate batch conformance.';


--
-- Name: COLUMN certificates.is_conforming_spec; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.is_conforming_spec IS 'Boolean conformance flag. True indicates that ALL required tests meet specification limits and no mandatory specification tests are missing. Calculated automatically by CertificatesService.CalculateAndSaveCertificateTests.';


--
-- Name: COLUMN certificates.is_conforming_uncertainty; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.is_conforming_uncertainty IS 'Boolean guard-band conformance flag implementing ISO/IEC 17025 / ILAC-G8 decision rules. True indicates that both the lower bound [value - U] and upper bound [value + U] fall within the specification acceptance range for all tests.';


--
-- Name: COLUMN certificates.is_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.is_submitted IS 'Boolean status flag. True indicates the Quality Certificate has been formally approved and released with a 21 CFR Part 11 electronic signature.';


--
-- Name: COLUMN certificates.user_submitted_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.user_submitted_id IS 'Foreign key referencing public.users(id) (nullable). The authorized QC manager / Qualified Person who signed and released the certificate.';


--
-- Name: COLUMN certificates.date_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.date_submitted IS 'Timestamp with time zone when the certificate was signed and released.';


--
-- Name: COLUMN certificates.comments_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.comments_submitted IS 'Quality assurance release disposition notes, authorized deviations, or release comments.';


--
-- Name: COLUMN certificates.certificate_replaced_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.certificate_replaced_id IS 'Foreign key referencing public.certificates(id) (nullable). Points to the previous certificate revision that this document supersedes.';


--
-- Name: COLUMN certificates.is_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.is_cancelled IS 'Boolean status flag. True indicates the certificate was officially revoked or cancelled.';


--
-- Name: COLUMN certificates.user_cancelled_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.user_cancelled_id IS 'Foreign key referencing public.users(id) (nullable). The user who revoked the certificate.';


--
-- Name: COLUMN certificates.date_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.date_cancelled IS 'Timestamp with time zone when the certificate was cancelled.';


--
-- Name: COLUMN certificates.comments_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.certificates.comments_cancelled IS 'Mandatory documented justification explaining why the quality certificate was revoked.';


--
-- Name: certification_headers_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.certificates ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.certification_headers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: control_codes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.control_codes (
    id bigint NOT NULL,
    material_id bigint NOT NULL,
    code character varying(50) NOT NULL,
    is_reception_received boolean DEFAULT false NOT NULL,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.control_codes OWNER TO postgres;

--
-- Name: TABLE control_codes; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.control_codes IS 'Central batch/lot identification and inventory tracking table. Every physical batch of manufactured product, raw material delivery, purchased reagent lot, or in-house prepared reagent is assigned a unique control code linked to its material. Serves as the primary traceability anchor across sample receptions, testing worksheets, quality certificates, and reagent genealogy.';


--
-- Name: COLUMN control_codes.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.control_codes.id IS 'Primary key. Unique 64-bit integer identifier for the control code record.';


--
-- Name: COLUMN control_codes.material_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.control_codes.material_id IS 'Foreign key referencing public.materials(id). The specific material, chemical, or product to which this batch/lot belongs.';


--
-- Name: COLUMN control_codes.code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.control_codes.code IS 'Alphanumeric batch/control code string (up to 50 characters). Unique per material. Must contain no whitespace (enforced by regex /^\S*$/). In sample reception dialogs (CertificationDialog, VerificationDialog), users can select an existing control code or enter a new one, which is verified for uniqueness against the selected material via UniquenessChecker.';


--
-- Name: COLUMN control_codes.is_reception_received; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.control_codes.is_reception_received IS 'Boolean status flag. Automatically updated from false to true when any sample reception referencing this control code is accepted into the laboratory (ReceptionsService.ReceiveReception). Signals that physical samples of this batch have been received in the lab.';


--
-- Name: COLUMN control_codes.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.control_codes.date_created IS 'Timestamp with time zone when the control code was generated. Defaults to clock_timestamp().';


--
-- Name: electronic_signatures; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.electronic_signatures (
    id bigint NOT NULL,
    version bigint DEFAULT 1 NOT NULL,
    entity_name character varying(50) NOT NULL,
    entity_id bigint NOT NULL,
    signer_user_id bigint NOT NULL,
    signature_meaning character varying(50) NOT NULL,
    signing_timestamp timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    payload_sha256 character varying(64) NOT NULL,
    signature_manifest_text text NOT NULL,
    client_ip character varying(45) NOT NULL
);


ALTER TABLE public.electronic_signatures OWNER TO postgres;

--
-- Name: TABLE electronic_signatures; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.electronic_signatures IS 'Cryptographic electronic signature ledger enforcing 21 CFR Part 11 and EU GMP Annex 11 compliance. Stores legally binding digital signatures executed when laboratory personnel submit, validate, approve, or cancel critical quality documents (forms, specifications, test reports, quality certificates). Includes SHA-256 payload digests and human-readable signature manifests.';


--
-- Name: COLUMN electronic_signatures.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.id IS 'Primary key. Unique 64-bit integer identifier for the electronic signature record.';


--
-- Name: COLUMN electronic_signatures.version; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.version IS 'Monotonically increasing sequence number (defaults to 1) indicating the revision of the signature on a given entity record (e.g., Version 1 for initial submission, Version 2 for revision/approval, Version 3 for cancellation).';


--
-- Name: COLUMN electronic_signatures.entity_name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.entity_name IS 'Name of the audited domain entity/table to which the signature applies (e.g., ''forms'', ''specs'', ''reports'', ''certificates'').';


--
-- Name: COLUMN electronic_signatures.entity_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.entity_id IS 'Primary key identifier of the specific domain record being digitally signed (e.g., forms.id, specs.id, certificates.id).';


--
-- Name: COLUMN electronic_signatures.signer_user_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.signer_user_id IS 'Foreign key referencing public.users(id). The authenticated user who entered their credentials and executed the signature.';


--
-- Name: COLUMN electronic_signatures.signature_meaning; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.signature_meaning IS 'Legally defined statement of intent / meaning of the signature (e.g., ''Submission'', ''Validation'', ''Approval'', ''Cancellation''). Specifies the signer''s regulatory responsibility pursuant to 21 CFR § 11.50.';


--
-- Name: COLUMN electronic_signatures.signing_timestamp; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.signing_timestamp IS 'Cryptographic timestamp with time zone at the exact instant the signature was sealed. Defaults to clock_timestamp().';


--
-- Name: COLUMN electronic_signatures.payload_sha256; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.payload_sha256 IS 'Hex-encoded 64-character SHA-256 cryptographic hash of the canonical JSON representation of the entity state at the moment of signing. Guarantees tamper-evidence and data integrity: any post-signature tampering invalidates the hash verification.';


--
-- Name: COLUMN electronic_signatures.signature_manifest_text; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.signature_manifest_text IS 'Human-readable text manifest summarizing the signed record details, signer full name, user tag, signature meaning, and timestamp. Rendered in the client UI via SignatureManifestBlock.tsx for inspection during audits.';


--
-- Name: COLUMN electronic_signatures.client_ip; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.electronic_signatures.client_ip IS 'Network IPv4/IPv6 client IP address from which the signature action was executed.';


--
-- Name: electronic_signatures_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.electronic_signatures ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.electronic_signatures_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: equipment_calibration_statuses; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.equipment_calibration_statuses (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.equipment_calibration_statuses OWNER TO postgres;

--
-- Name: TABLE equipment_calibration_statuses; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.equipment_calibration_statuses IS 'Lookup catalog for metrological calibration outcomes: 1 = ''Pass'' (metrology results conform fully to manufacturer tolerances and uncertainty limits), 2 = ''Fail'' (out-of-tolerance calibration requiring instrument repair or retirement), 3 = ''Limited Use'' (calibrated with restricted operational range or derated accuracy limits).';


--
-- Name: COLUMN equipment_calibration_statuses.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibration_statuses.id IS 'Primary key. Unique identifier for the calibration outcome status.';


--
-- Name: COLUMN equipment_calibration_statuses.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibration_statuses.name IS 'Unique name of the calibration status (''Pass'', ''Fail'', ''Limited Use'').';


--
-- Name: equipment_calibrations; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.equipment_calibrations (
    id bigint NOT NULL,
    equipment_id bigint NOT NULL,
    calibration_date date NOT NULL,
    expiration_date date NOT NULL,
    certificate_number character varying(100) NOT NULL,
    calibrated_by character varying(100) NOT NULL,
    status_id bigint NOT NULL,
    reference_standards_used text,
    expanded_uncertainty numeric,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.equipment_calibrations OWNER TO postgres;

--
-- Name: TABLE equipment_calibrations; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.equipment_calibrations IS 'Historical calibration log and certificate registry for laboratory instruments. Adding or updating a calibration certificate in EquipmentCalibrationDialog.tsx automatically propagates the expiration_date to equipments.next_calibration_due and restores the instrument status to ''Active''.';


--
-- Name: COLUMN equipment_calibrations.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.id IS 'Primary key. Unique 64-bit integer identifier for the calibration event.';


--
-- Name: COLUMN equipment_calibrations.equipment_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.equipment_id IS 'Foreign key referencing public.equipments(id). The laboratory instrument subjected to calibration.';


--
-- Name: COLUMN equipment_calibrations.calibration_date; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.calibration_date IS 'Date when the physical calibration procedure was performed.';


--
-- Name: COLUMN equipment_calibrations.expiration_date; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.expiration_date IS 'Date when this calibration certificate expires. Automatically updates equipments.next_calibration_due.';


--
-- Name: COLUMN equipment_calibrations.certificate_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.certificate_number IS 'Unique external or internal calibration certificate tracking number (maximum 100 characters, e.g., ''CAL-2026-09871'').';


--
-- Name: COLUMN equipment_calibrations.calibrated_by; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.calibrated_by IS 'Name of the accredited metrology calibration service provider or internal calibration technician (maximum 100 characters).';


--
-- Name: COLUMN equipment_calibrations.status_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.status_id IS 'Foreign key referencing public.equipment_calibration_statuses(id) (1=''Pass'', 2=''Fail'', 3=''Limited Use'').';


--
-- Name: COLUMN equipment_calibrations.reference_standards_used; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.reference_standards_used IS 'Text details of traceable reference standards (e.g., NIST-traceable weights, calibrated quartz cuvettes) utilized during the calibration.';


--
-- Name: COLUMN equipment_calibrations.expanded_uncertainty; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.expanded_uncertainty IS 'Expanded measurement uncertainty of the calibration method itself (NUMERIC), as stated on the calibration certificate.';


--
-- Name: COLUMN equipment_calibrations.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_calibrations.date_created IS 'Timestamp with time zone when the calibration record was logged into the system. Defaults to clock_timestamp().';


--
-- Name: equipment_calibrations_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.equipment_calibrations ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.equipment_calibrations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: equipments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.equipments (
    id bigint NOT NULL,
    equipment_code character varying(50) NOT NULL,
    name character varying(100) NOT NULL,
    manufacturer character varying(100),
    model character varying(100),
    serial_number character varying(100) NOT NULL,
    location character varying(100),
    status_id bigint NOT NULL,
    calibration_interval_days integer DEFAULT 365,
    next_calibration_due date,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.equipments OWNER TO postgres;

--
-- Name: TABLE equipments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.equipments IS 'Master inventory register of laboratory instruments, analytical balances, chromatography systems, and spectrophotometers. Tracks physical location, serial numbers, calibration schedules, and operational readiness under ISO/IEC 17025 and 21 CFR Part 211.';


--
-- Name: COLUMN equipments.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.id IS 'Primary key. Unique 64-bit integer identifier for the equipment asset.';


--
-- Name: COLUMN equipments.equipment_code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.equipment_code IS 'Unique laboratory internal asset tag or barcode (2 to 20 characters, e.g., ''BAL-001'', ''HPLC-UV-03''). Used on sample worksheets and equipment selection dialogs.';


--
-- Name: COLUMN equipments.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.name IS 'Descriptive equipment title (2 to 100 characters, e.g., ''Analytical Balance XP205'', ''UV-Vis Spectrophotometer Evolution 300'').';


--
-- Name: COLUMN equipments.manufacturer; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.manufacturer IS 'Name of the equipment manufacturer or OEM (maximum 100 characters, e.g., ''Mettler Toledo'', ''Waters'', ''Agilent'').';


--
-- Name: COLUMN equipments.model; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.model IS 'Manufacturer model number or instrument family (maximum 100 characters, e.g., ''Alliance e2695'', ''XS204'').';


--
-- Name: COLUMN equipments.serial_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.serial_number IS 'Unique manufacturer serial number (maximum 100 characters). Enforces instrument hardware identity.';


--
-- Name: COLUMN equipments.location; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.location IS 'Laboratory room, bench, or cleanroom zone where the instrument is installed (maximum 100 characters, e.g., ''QC Phys-Chem Room 204'').';


--
-- Name: COLUMN equipments.status_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.status_id IS 'Foreign key referencing public.equipment_statuses(id). Operational state of the instrument. Automatically set to ''Active'' when a successful calibration is recorded in EquipmentsService.AddEquipmentCalibration.';


--
-- Name: COLUMN equipments.calibration_interval_days; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.calibration_interval_days IS 'Number of days between required periodic recalibrations (integer, defaults to 365 days / 1 year).';


--
-- Name: COLUMN equipments.next_calibration_due; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.next_calibration_due IS 'Calendar date when the instrument must next undergo calibration. Automatically updated from the expiration_date of the most recently recorded calibration certificate.';


--
-- Name: COLUMN equipments.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipments.date_created IS 'Timestamp with time zone when the equipment asset was registered in the database. Defaults to clock_timestamp().';


--
-- Name: equipment_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.equipments ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.equipment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: equipment_statuses; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.equipment_statuses (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.equipment_statuses OWNER TO postgres;

--
-- Name: TABLE equipment_statuses; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.equipment_statuses IS 'Lookup catalog for operational status of analytical laboratory instruments: 1 = ''Active'' (calibrated, qualified, and authorized for routine testing), 2 = ''Inactive'' (standby or temporarily decommissioned), 3 = ''Calibration Due'' (calibration overdue, locked from testing), 4 = ''Out of Service'' (defective, undergoing repair, or failed calibration).';


--
-- Name: COLUMN equipment_statuses.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_statuses.id IS 'Primary key. Unique identifier for the equipment operational status.';


--
-- Name: COLUMN equipment_statuses.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.equipment_statuses.name IS 'Unique status name (''Active'', ''Inactive'', ''Calibration Due'', ''Out of Service'').';


--
-- Name: form_condition_evals; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_condition_evals (
    id bigint NOT NULL,
    form_id bigint NOT NULL,
    test_id bigint NOT NULL,
    key_idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    result numeric,
    expected_result numeric NOT NULL,
    is_match boolean DEFAULT false NOT NULL,
    note character varying(20)
);


ALTER TABLE public.form_condition_evals OWNER TO postgres;

--
-- Name: TABLE form_condition_evals; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.form_condition_evals IS 'Benchmark test cases verifying parameter condition logic (form_params.condition). Validates that conditional acceptance rules correctly yield 1 (pass) or 0 (fail) against known test input values.';


--
-- Name: COLUMN form_condition_evals.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.id IS 'Primary key. Unique 64-bit integer identifier for the condition evaluation test row.';


--
-- Name: COLUMN form_condition_evals.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.form_id IS 'Foreign key referencing public.forms(id). The parent form template.';


--
-- Name: COLUMN form_condition_evals.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.test_id IS 'Foreign key referencing public.tests(id). The parameter whose condition is being verified.';


--
-- Name: COLUMN form_condition_evals.key_idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.key_idx IS 'Foreign key component referencing public.form_params(form_id, test_id, idx) and public.test_values(test_id, idx). Zero-based index identifying the specific test value definition.';


--
-- Name: COLUMN form_condition_evals.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.value IS 'Test input value passed into the condition expression.';


--
-- Name: COLUMN form_condition_evals.result; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.result IS 'Actual boolean outcome evaluated by the rule engine (1 for true/conforming, 0 for false/non-conforming).';


--
-- Name: COLUMN form_condition_evals.expected_result; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.expected_result IS 'Expected outcome (1 for pass, 0 for fail) specified by the form author.';


--
-- Name: COLUMN form_condition_evals.is_match; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.is_match IS 'Boolean flag. True indicates result matches expected_result.';


--
-- Name: COLUMN form_condition_evals.note; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_condition_evals.note IS 'Short explanation of the test condition boundary (maximum 20 characters, e.g., ''Upper limit'', ''Nominal pass'').';


--
-- Name: form_condition_evals_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.form_condition_evals ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.form_condition_evals_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: form_eval_params; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_eval_params (
    eval_id bigint NOT NULL,
    form_id bigint NOT NULL,
    test_id bigint NOT NULL,
    idx integer NOT NULL,
    value numeric,
    expected_value numeric,
    is_match boolean DEFAULT false NOT NULL
);


ALTER TABLE public.form_eval_params OWNER TO postgres;

--
-- Name: TABLE form_eval_params; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.form_eval_params IS 'Input variables and expected calculated outputs for form validation test cases (form_evals). During form verification, the QCFormula engine calculates the actual results for all formulas and compares them against expected_value. If all match, is_match is stamped true.';


--
-- Name: COLUMN form_eval_params.eval_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.eval_id IS 'Primary key and foreign key referencing public.form_evals(id). The parent validation test case.';


--
-- Name: COLUMN form_eval_params.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.form_id IS 'Foreign key referencing public.forms(id). The form template.';


--
-- Name: COLUMN form_eval_params.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.test_id IS 'Foreign key referencing public.tests(id). The parameter under test.';


--
-- Name: COLUMN form_eval_params.idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.idx IS 'Primary key. Array determination index (0 for scalar parameters, 0..N for replicated array values).';


--
-- Name: COLUMN form_eval_params.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.value IS 'Input test value (for manual parameters) or engine-calculated result (for formula parameters).';


--
-- Name: COLUMN form_eval_params.expected_value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.expected_value IS 'Authoritative pre-calculated benchmark value. Used to verify formula accuracy.';


--
-- Name: COLUMN form_eval_params.is_match; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_eval_params.is_match IS 'Boolean verification flag. True indicates the calculated formula result matches expected_value within tolerance.';


--
-- Name: form_evals; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_evals (
    id bigint NOT NULL,
    form_id bigint NOT NULL,
    description text
);


ALTER TABLE public.form_evals OWNER TO postgres;

--
-- Name: TABLE form_evals; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.form_evals IS 'Validation benchmark test cases designed to prove the algorithmic accuracy of form formulas under 21 CFR Part 11 software verification rules. Before a form template can be validated (is_validated = true), all defined test cases must evaluate successfully without errors.';


--
-- Name: COLUMN form_evals.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_evals.id IS 'Primary key. Unique 64-bit integer identifier for the validation test case.';


--
-- Name: COLUMN form_evals.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_evals.form_id IS 'Foreign key referencing public.forms(id). The form template being verified.';


--
-- Name: COLUMN form_evals.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_evals.description IS 'Descriptive title or test scenario name (e.g., ''Nominal standard weight test case'', ''Boundary condition - maximum LOD'').';


--
-- Name: form_evals_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.form_evals ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.form_evals_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: form_groups; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_groups (
    id bigint NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    is_form_validated boolean DEFAULT false NOT NULL,
    nr_ord bigint DEFAULT 0 NOT NULL
);


ALTER TABLE public.form_groups OWNER TO postgres;

--
-- Name: TABLE form_groups; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.form_groups IS 'Logical family or category of dynamic analytical worksheet forms (e.g., ''Dissolution Testing Forms'', ''Heavy Metals Assay Forms'', ''Loss on Drying Forms''). Controls overarching validation status across form versions.';


--
-- Name: COLUMN form_groups.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_groups.id IS 'Primary key. Unique 64-bit integer identifier for the form group.';


--
-- Name: COLUMN form_groups.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_groups.name IS 'Unique name of the form family (3 to 50 characters). Validated for uniqueness via FormGroupDialog.tsx.';


--
-- Name: COLUMN form_groups.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_groups.description IS 'Optional extended description of the testing domain and analytical methodologies handled by this form group.';


--
-- Name: COLUMN form_groups.is_form_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_groups.is_form_validated IS 'Boolean status flag. Automatically updated to true when any form version within this group achieves validation approval (FormsService.ValidateForm). Signals that test definitions associated with this group are locked from structurally breaking changes.';


--
-- Name: COLUMN form_groups.nr_ord; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_groups.nr_ord IS 'Numeric display order index (defaults to 0) controlling grouping sequence in client menus.';


--
-- Name: form_groups_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.form_groups ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.form_groups_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: form_param_values; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_param_values (
    form_id bigint NOT NULL,
    test_id bigint NOT NULL,
    key_idx integer DEFAULT 0 NOT NULL,
    is_calculated boolean DEFAULT false NOT NULL,
    formula text,
    formula_dependencies text,
    code_related_arrays character varying(50),
    has_condition boolean DEFAULT false NOT NULL,
    condition character varying(255),
    condition_note character varying(150),
    is_required boolean DEFAULT false NOT NULL,
    default_value numeric,
    nr_ord_calc bigint DEFAULT 0 NOT NULL,
    nr_ord bigint DEFAULT 0 NOT NULL
);


ALTER TABLE public.form_param_values OWNER TO postgres;

--
-- Name: TABLE form_param_values; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.form_param_values IS 'Parameter definitions within a form template. Maps analytical tests (tests) into form fields as raw inputs or calculated formulas. Defines mathematical expressions evaluated by QCFormula, topological evaluation order (nr_ord_calc), array relationships, and conditional pass/fail criteria.';


--
-- Name: COLUMN form_param_values.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.form_id IS 'Primary key and foreign key referencing public.forms(id). The parent form template.';


--
-- Name: COLUMN form_param_values.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test or parameter mapped to this form field.';


--
-- Name: COLUMN form_param_values.key_idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.key_idx IS 'Primary key and foreign key component referencing public.test_values(test_id, idx). Zero-based index identifying the specific test value definition (0 for scalar/array tests, or the dictionary entry index for dictionary tests).';


--
-- Name: COLUMN form_param_values.is_calculated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.is_calculated IS 'Boolean flag indicating whether this parameter is derived via a mathematical formula (true) or entered as a manual raw measurement (false).';


--
-- Name: COLUMN form_param_values.formula; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.formula IS 'Mathematical expression evaluated by the QCFormula ANTLR engine (e.g., ''ROUND(([tare_plus_sample] - [tare_dry]) / [sample_mass] * 100, 4)''). References scalar parameters as [code] and array parameters as [[code]]. Mandatory if is_calculated is true.';


--
-- Name: COLUMN form_param_values.formula_dependencies; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.formula_dependencies IS 'Extracted list of test variable codes upon which this formula depends. Populated automatically by the QCFormula dependency resolver.';


--
-- Name: COLUMN form_param_values.code_related_arrays; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.code_related_arrays IS 'Test code string (maximum 50 characters) identifying an associated array test if this calculation parameter aggregates or relates to array determinations.';


--
-- Name: COLUMN form_param_values.has_condition; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.has_condition IS 'Boolean flag indicating that this parameter possesses an acceptance rule / condition. In FormParamDialog.tsx, when true, condition and condition_note are mandatory, and at least one condition evaluation verification test case is required.';


--
-- Name: COLUMN form_param_values.condition; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.condition IS 'Boolean condition expression (maximum 255 characters, e.g., ''[value] >= 95.0 && [value] <= 105.0''). Validated via FormsService.ValidateCondition.';


--
-- Name: COLUMN form_param_values.condition_note; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.condition_note IS 'Human-readable specification note or warning text displayed if the condition is not met (maximum 150 characters, e.g., ''Between 95.0% and 105.0%'').';


--
-- Name: COLUMN form_param_values.is_required; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.is_required IS 'Boolean flag specifying whether a value for this parameter is strictly required before the worksheet can be completed.';


--
-- Name: COLUMN form_param_values.default_value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.default_value IS 'Default preset numeric value (e.g., 1.000 for standard volume, or 0).';


--
-- Name: COLUMN form_param_values.nr_ord_calc; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.nr_ord_calc IS 'Topological calculation sequence order. Derived automatically by resolving the Directed Acyclic Graph (DAG) of formula dependencies. Formulas are evaluated strictly in ascending order of nr_ord_calc to guarantee all dependent inputs are calculated prior to consumption.';


--
-- Name: COLUMN form_param_values.nr_ord; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.form_param_values.nr_ord IS 'Visual display sequence order controlling the arrangement of parameter input rows in the user interface.';


--
-- Name: form_params; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_params (
    form_id bigint NOT NULL,
    test_id bigint NOT NULL
);


ALTER TABLE public.form_params OWNER TO postgres;

--
-- Name: forms; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.forms (
    id bigint NOT NULL,
    form_group_id bigint NOT NULL,
    version character varying(50) NOT NULL,
    days_active_for_editing integer DEFAULT 10 NOT NULL,
    is_customized boolean DEFAULT false NOT NULL,
    custom_nav text,
    is_submitted boolean DEFAULT false NOT NULL,
    user_submitted_id bigint,
    date_submitted timestamp with time zone,
    comments_submitted text,
    is_validated boolean DEFAULT false NOT NULL,
    user_validated_id bigint,
    date_validated timestamp with time zone,
    comments_validated text,
    is_cancelled boolean DEFAULT false NOT NULL,
    user_cancelled_id bigint,
    date_cancelled timestamp with time zone,
    comments_cancelled text
);


ALTER TABLE public.forms OWNER TO postgres;

--
-- Name: TABLE forms; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.forms IS 'Version-controlled dynamic analytical worksheet templates. Encapsulates formula calculation graphs, topological evaluation orders, conditional rules, and software validation datasets. Enforces GxP lifecycle state progression: Draft -> Submitted -> Validated -> Cancelled, accompanied by 21 CFR Part 11 electronic signatures.';


--
-- Name: COLUMN forms.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.id IS 'Primary key. Unique 64-bit integer identifier for the form template.';


--
-- Name: COLUMN forms.form_group_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.form_group_id IS 'Foreign key referencing public.form_groups(id). The parent group / test family to which this form template belongs.';


--
-- Name: COLUMN forms.version; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.version IS 'Version number string (maximum 50 characters, e.g., ''1.0'', ''2.1''). Unique per form group.';


--
-- Name: COLUMN forms.days_active_for_editing; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.days_active_for_editing IS 'Grace period in days (integer, defaults to 10) during which a worksheet instance generated from this form remains editable. Once this elapsed time expires following creation, the worksheet automatically becomes locked (is_readonly = true).';


--
-- Name: COLUMN forms.is_customized; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.is_customized IS 'Boolean flag indicating that this form relies on a dedicated, specialized frontend UI component rather than standard auto-rendered grid layout. In FormDialog.tsx, when checked, custom_nav is mandatory.';


--
-- Name: COLUMN forms.custom_nav; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.custom_nav IS 'Frontend component route or navigation tag (e.g., ''TestingFormA'') defining the custom layout renderer. Mandatory if is_customized is true; nullable if standard generic rendering is used.';


--
-- Name: COLUMN forms.is_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.is_submitted IS 'Boolean lifecycle flag. True indicates the form template has been finalized and submitted for formal verification.';


--
-- Name: COLUMN forms.user_submitted_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.user_submitted_id IS 'Foreign key referencing public.users(id) (nullable). The form author who submitted the template.';


--
-- Name: COLUMN forms.date_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.date_submitted IS 'Timestamp with time zone when the form was submitted.';


--
-- Name: COLUMN forms.comments_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.comments_submitted IS 'Author notes, design rationale, or change summary recorded at submission.';


--
-- Name: COLUMN forms.is_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.is_validated IS 'Boolean approval flag. When true, the form is validated for routine production testing. Validation requires that all verification test cases (form_evals) PASS. Approving a form creates an electronic signature, marks form_groups.is_form_validated = true, and locks tests.is_form_validated = true for all referenced tests.';


--
-- Name: COLUMN forms.user_validated_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.user_validated_id IS 'Foreign key referencing public.users(id) (nullable). The QC supervisor / system owner who validated and approved the form.';


--
-- Name: COLUMN forms.date_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.date_validated IS 'Timestamp with time zone when validation approval was granted.';


--
-- Name: COLUMN forms.comments_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.comments_validated IS 'Formal validation approval remarks recorded by the QC reviewer.';


--
-- Name: COLUMN forms.is_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.is_cancelled IS 'Boolean lifecycle flag. True indicates the form template was cancelled or superseded. Cancelled forms cannot be selected for new sample receptions or measurements.';


--
-- Name: COLUMN forms.user_cancelled_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.user_cancelled_id IS 'Foreign key referencing public.users(id) (nullable). The user who cancelled the form template.';


--
-- Name: COLUMN forms.date_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.date_cancelled IS 'Timestamp with time zone when the form was cancelled.';


--
-- Name: COLUMN forms.comments_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.forms.comments_cancelled IS 'Mandatory documented justification explaining why the form was cancelled.';


--
-- Name: forms_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.forms ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.forms_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: material_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.material_tests (
    material_id bigint NOT NULL,
    test_id bigint NOT NULL
);


ALTER TABLE public.material_tests OWNER TO postgres;

--
-- Name: TABLE material_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.material_tests IS 'Many-to-many junction table associating candidate analytical tests with a material. Represents the universe of tests that can be configured on specifications or performed on samples of this material. Restricted to non-parameter tests (is_param = false).';


--
-- Name: COLUMN material_tests.material_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.material_tests.material_id IS 'Primary key and foreign key referencing public.materials(id). The material to which the test is assigned.';


--
-- Name: COLUMN material_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.material_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test eligible to be performed on the material.';


--
-- Name: materials; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.materials (
    id bigint NOT NULL,
    name character varying(50) NOT NULL,
    code character varying(10) NOT NULL,
    description text,
    norm_id bigint,
    is_product boolean DEFAULT false NOT NULL,
    is_raw_material boolean DEFAULT false NOT NULL,
    is_reagent boolean DEFAULT false NOT NULL,
    is_certified_reference boolean DEFAULT false NOT NULL,
    cas_number character varying(20),
    date_created timestamp with time zone NOT NULL,
    is_obsolete boolean DEFAULT false NOT NULL,
    date_obsolete timestamp with time zone,
    comments_obsolete text
);


ALTER TABLE public.materials OWNER TO postgres;

--
-- Name: TABLE materials; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.materials IS 'Master item catalog covering manufactured finished products, raw materials, intermediates, chemical reagents, and certified reference materials (CRMs). Dictates whether an item undergoes standard QC release testing, is tracked as a reagent in lab inventory, or requires strict metrological traceability.';


--
-- Name: COLUMN materials.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.id IS 'Primary key. Unique 64-bit integer identifier for the material.';


--
-- Name: COLUMN materials.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.name IS 'Unique descriptive name of the material (3 to 50 characters, e.g., ''Aspirin Active Substance'', ''Ethanol 96%'', ''Potassium Dichromate CRM''). Validated for uniqueness on the server and client.';


--
-- Name: COLUMN materials.code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.code IS 'Unique uppercase alphanumeric material code (2 to 10 characters, regex /^[A-Z][A-Z0-9]*$/). Used for inventory identification and batch code generation.';


--
-- Name: COLUMN materials.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.description IS 'Optional text notes detailing chemical grade, storage conditions, or physical specifications.';


--
-- Name: COLUMN materials.norm_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.norm_id IS 'Foreign key referencing public.norms(id) (nullable). Identifies the primary pharmacopeial monograph or compendial standard governing this material.';


--
-- Name: COLUMN materials.is_product; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.is_product IS 'Boolean flag designating the item as a manufactured finished product eligible for production release and customer Certificate of Analysis generation.';


--
-- Name: COLUMN materials.is_raw_material; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.is_raw_material IS 'Boolean flag designating the item as an incoming raw material, active substance, or excipient requiring intake QC verification.';


--
-- Name: COLUMN materials.is_reagent; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.is_reagent IS 'Boolean flag designating the item as a laboratory chemical reagent or volumetric solution. Reagents are filtered out in general views unless the user possesses lab or QC roles (is_lab_pers or is_qc_pers). Managed via ReagentsPage.tsx and reagent_lots.';


--
-- Name: COLUMN materials.is_certified_reference; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.is_certified_reference IS 'Boolean flag indicating that this material is a Certified Reference Material (CRM) requiring strict metrological traceability and certificate of analysis validation under ISO 17034 / ISO/IEC 17025.';


--
-- Name: COLUMN materials.cas_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.cas_number IS 'Chemical Abstracts Service (CAS) registry number (maximum 20 characters, e.g., ''50-78-2'' for Acetylsalicylic acid). Used primarily for chemical identification and reagent safety.';


--
-- Name: COLUMN materials.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.date_created IS 'Timestamp with time zone when the material was registered in the database.';


--
-- Name: COLUMN materials.is_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.is_obsolete IS 'Soft-deletion flag. Set via MaterialsService.ToggleObsolete. When true, prevents initiating new sample receptions or specifications. Setting to true stamps date_obsolete with UTC timestamp and stores comments_obsolete; reactivating clears both fields to NULL.';


--
-- Name: COLUMN materials.date_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.date_obsolete IS 'Timestamp with time zone when the material was retired. Cleared to NULL if reactivated.';


--
-- Name: COLUMN materials.comments_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.materials.comments_obsolete IS 'Mandatory documented justification explaining why the material was marked obsolete. Cleared to NULL if reactivated.';


--
-- Name: materials_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.materials ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.materials_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: measurements; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurements (
    id bigint NOT NULL,
    reception_id bigint NOT NULL,
    form_id bigint,
    comments text,
    use_default_equipment boolean DEFAULT true NOT NULL,
    is_reported boolean DEFAULT false NOT NULL,
    user_reported_id bigint,
    date_reported timestamp with time zone,
    is_readonly boolean DEFAULT false NOT NULL,
    date_readonly timestamp with time zone,
    user_updated_id bigint,
    date_updated timestamp with time zone,
    user_created_id bigint NOT NULL,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.measurements OWNER TO postgres;

--
-- Name: TABLE measurements; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurements IS 'Laboratory testing worksheet execution sessions. Records raw observations, formula evaluations, and test results for a sample reception. Captures exact instrument serial numbers, chemical reagent lots, and SOP revisions used during execution. Enforces automatic read-only locking upon report inclusion or expiration of form editing days.';


--
-- Name: COLUMN measurements.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.id IS 'Primary key. Unique 64-bit integer identifier for the measurement worksheet session.';


--
-- Name: COLUMN measurements.reception_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.reception_id IS 'Foreign key referencing public.receptions(id). The sample reception being analyzed.';


--
-- Name: COLUMN measurements.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.form_id IS 'Foreign key referencing public.forms(id) (nullable). The structured dynamic form template used for executing calculations, if applicable.';


--
-- Name: COLUMN measurements.comments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.comments IS 'Analyst bench notes, environmental conditions, or procedural observations recorded during worksheet execution.';


--
-- Name: COLUMN measurements.use_default_equipment; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.use_default_equipment IS 'Boolean flag (defaults to true). When true, the worksheet utilizes the standard instruments defined in test_equipments; when false, analyst custom-selects specific instrument assets stored in measurement_equipments.';


--
-- Name: COLUMN measurements.is_reported; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.is_reported IS 'Boolean status flag. True indicates that the test results from this worksheet have been included into a formal submitted test report (reports). Prevents subsequent tampering with raw data.';


--
-- Name: COLUMN measurements.user_reported_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.user_reported_id IS 'Foreign key referencing public.users(id) (nullable). The user who incorporated this measurement session into a test report.';


--
-- Name: COLUMN measurements.date_reported; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.date_reported IS 'Timestamp with time zone when the results were reported.';


--
-- Name: COLUMN measurements.is_readonly; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.is_readonly IS 'Boolean lock flag (defaults to false). Automatically set to true when results are reported or after forms.days_active_for_editing has elapsed. Locks all child measurement_tests and measurement_params from modification.';


--
-- Name: COLUMN measurements.date_readonly; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.date_readonly IS 'Timestamp with time zone when the worksheet was transitioned to read-only status.';


--
-- Name: COLUMN measurements.user_updated_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.user_updated_id IS 'Foreign key referencing public.users(id) (nullable). The user who performed the most recent edit.';


--
-- Name: COLUMN measurements.date_updated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.date_updated IS 'Timestamp with time zone of the most recent worksheet modification.';


--
-- Name: COLUMN measurements.user_created_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.user_created_id IS 'Foreign key referencing public.users(id). The laboratory analyst who initiated the measurement worksheet.';


--
-- Name: COLUMN measurements.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurements.date_created IS 'Timestamp with time zone when the worksheet session was created. Defaults to clock_timestamp().';


--
-- Name: measurement_details_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.measurements ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.measurement_details_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: measurement_equipments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurement_equipments (
    measurement_id bigint NOT NULL,
    equipment_id bigint NOT NULL
);


ALTER TABLE public.measurement_equipments OWNER TO postgres;

--
-- Name: TABLE measurement_equipments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurement_equipments IS 'Many-to-many junction table logging the specific laboratory instruments and balances (equipments) utilized during a measurement worksheet session. Guarantees complete hardware traceability for ISO/IEC 17025 audits.';


--
-- Name: COLUMN measurement_equipments.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_equipments.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The testing worksheet session.';


--
-- Name: COLUMN measurement_equipments.equipment_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_equipments.equipment_id IS 'Primary key and foreign key referencing public.equipments(id). The instrument utilized during the test.';


--
-- Name: measurement_params; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurement_params (
    measurement_id bigint NOT NULL,
    form_id bigint NOT NULL,
    test_id bigint NOT NULL,
    idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    is_conforming_condition boolean DEFAULT false NOT NULL,
    certified_reference_certificate_id bigint,
    certified_reference_control_code_id bigint,
    user_updated_id bigint,
    date_updated timestamp with time zone,
    user_created_id bigint NOT NULL,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.measurement_params OWNER TO postgres;

--
-- Name: TABLE measurement_params; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurement_params IS 'Intermediate calculation variables and raw parameter inputs captured during dynamic form worksheet execution. Maintains parameter-level acceptance status (is_conforming_condition) and metrological links to Certified Reference Materials (CRMs).';


--
-- Name: COLUMN measurement_params.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The parent worksheet session.';


--
-- Name: COLUMN measurement_params.form_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.form_id IS 'Primary key and foreign key referencing public.forms(id). The active form template.';


--
-- Name: COLUMN measurement_params.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.test_id IS 'Primary key and foreign key referencing public.tests(id). The specific parameter test definition.';


--
-- Name: COLUMN measurement_params.idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.idx IS 'Primary key. Array determination index (0 for scalar parameters, 0..N for array inputs).';


--
-- Name: COLUMN measurement_params.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.value IS 'Input raw measurement value or formula-calculated intermediate result.';


--
-- Name: COLUMN measurement_params.is_conforming_condition; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.is_conforming_condition IS 'Boolean status flag. True indicates the parameter satisfies the conditional acceptance rule defined in form_params.condition.';


--
-- Name: COLUMN measurement_params.certified_reference_certificate_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.certified_reference_certificate_id IS 'Foreign key referencing public.certificates(id) (nullable). Populated when this parameter value is calibrated against or sourced from an internal Quality Certificate for a certified reference batch via SelectCrmDialog.tsx.';


--
-- Name: COLUMN measurement_params.certified_reference_control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.certified_reference_control_code_id IS 'Foreign key referencing public.control_codes(id) (nullable). Populated when this parameter value is sourced from a supplier CRM reagent lot Certificate of Analysis (reagent_supplier_lot_cert_tests) via SelectCrmDialog.tsx.';


--
-- Name: COLUMN measurement_params.user_updated_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.user_updated_id IS 'Foreign key referencing public.users(id) (nullable). The user who last edited this parameter value.';


--
-- Name: COLUMN measurement_params.date_updated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.date_updated IS 'Timestamp with time zone of the most recent parameter edit.';


--
-- Name: COLUMN measurement_params.user_created_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.user_created_id IS 'Foreign key referencing public.users(id). The user who originally recorded the parameter.';


--
-- Name: COLUMN measurement_params.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_params.date_created IS 'Timestamp with time zone when the parameter was created. Defaults to clock_timestamp().';


--
-- Name: measurement_reagent_lots; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurement_reagent_lots (
    measurement_id bigint NOT NULL,
    control_code_id bigint NOT NULL
);


ALTER TABLE public.measurement_reagent_lots OWNER TO postgres;

--
-- Name: TABLE measurement_reagent_lots; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurement_reagent_lots IS 'Many-to-many junction table recording the chemical reagent lots and volumetric solutions (control_codes) consumed during a measurement worksheet session. Guarantees chemical consumable traceability.';


--
-- Name: COLUMN measurement_reagent_lots.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_reagent_lots.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The testing worksheet session.';


--
-- Name: COLUMN measurement_reagent_lots.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_reagent_lots.control_code_id IS 'Primary key and foreign key referencing public.control_codes(id). The specific reagent lot consumed during testing.';


--
-- Name: measurement_sop_versions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurement_sop_versions (
    measurement_id bigint NOT NULL,
    sop_version_id bigint NOT NULL
);


ALTER TABLE public.measurement_sop_versions OWNER TO postgres;

--
-- Name: TABLE measurement_sop_versions; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurement_sop_versions IS 'Many-to-many junction table capturing the exact revisions of Standard Operating Procedures (sop_versions) followed by the analyst during execution of a measurement worksheet. Ensures procedural compliance traceability.';


--
-- Name: COLUMN measurement_sop_versions.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_sop_versions.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The testing worksheet session.';


--
-- Name: COLUMN measurement_sop_versions.sop_version_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_sop_versions.sop_version_id IS 'Primary key and foreign key referencing public.sop_versions(id). The active SOP revision utilized for the test execution.';


--
-- Name: measurement_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.measurement_tests (
    measurement_id bigint NOT NULL,
    test_id bigint NOT NULL,
    idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    note character varying(20),
    user_updated_id bigint,
    date_updated timestamp with time zone,
    user_created_id bigint NOT NULL,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.measurement_tests OWNER TO postgres;

--
-- Name: TABLE measurement_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.measurement_tests IS 'Final measured test results recorded during a worksheet session. Supports both scalar results (idx = 0) and multi-replicate array results (idx = 0..N). Serves as the raw data source for testing reports (report_tests) and quality certificates (certificate_tests).';


--
-- Name: COLUMN measurement_tests.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The parent worksheet execution session.';


--
-- Name: COLUMN measurement_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test whose result was determined.';


--
-- Name: COLUMN measurement_tests.idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.idx IS 'Primary key. Numeric replicate index (0 for scalar tests, 0..N for replicated array determinations).';


--
-- Name: COLUMN measurement_tests.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.value IS 'The measured numerical result (or encoded enum key from test_enums). Captured via MeasurementTestDialog.tsx or auto-calculated from form parameters.';


--
-- Name: COLUMN measurement_tests.note; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.note IS 'Short analyst footnote or qualitative observation (maximum 20 characters, e.g., ''Re-injected'', ''Outlier rejected'').';


--
-- Name: COLUMN measurement_tests.user_updated_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.user_updated_id IS 'Foreign key referencing public.users(id) (nullable). The user who last updated this test value.';


--
-- Name: COLUMN measurement_tests.date_updated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.date_updated IS 'Timestamp with time zone when this test value was last updated.';


--
-- Name: COLUMN measurement_tests.user_created_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.user_created_id IS 'Foreign key referencing public.users(id). The analyst who recorded the initial measurement.';


--
-- Name: COLUMN measurement_tests.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.measurement_tests.date_created IS 'Timestamp with time zone when the measurement was originally logged. Defaults to clock_timestamp().';


--
-- Name: norms; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.norms (
    id bigint NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    date_created timestamp with time zone NOT NULL,
    is_obsolete boolean DEFAULT false NOT NULL,
    date_obsolete timestamp with time zone,
    comments_obsolete text
);


ALTER TABLE public.norms OWNER TO postgres;

--
-- Name: TABLE norms; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.norms IS 'Compendial standards, pharmacopeias, or regulatory references (e.g., ''USP 43'', ''Ph. Eur. 10'', ''ISO/IEC 17025'', ''ASTM D1298'', ''Internal QC Standard''). Provides governing normative authority for test methods, specifications, and standard operating procedures (SOPs).';


--
-- Name: COLUMN norms.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.id IS 'Primary key. Unique 64-bit integer identifier for the norm record.';


--
-- Name: COLUMN norms.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.name IS 'Unique title or designation of the governing standard (3 to 50 characters). Validated for uniqueness in NormDialog.tsx.';


--
-- Name: COLUMN norms.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.description IS 'Detailed description of the standard, governing body, publication edition, or scope.';


--
-- Name: COLUMN norms.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.date_created IS 'Timestamp with time zone when the norm was registered.';


--
-- Name: COLUMN norms.is_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.is_obsolete IS 'Soft-deletion flag. When true, prevents associating this norm with new materials, tests, or SOPs.';


--
-- Name: COLUMN norms.date_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.date_obsolete IS 'Timestamp with time zone when the norm was marked obsolete. Cleared to NULL if reactivated.';


--
-- Name: COLUMN norms.comments_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.norms.comments_obsolete IS 'Documented justification explaining why the norm is no longer valid or applicable. Cleared to NULL if reactivated.';


--
-- Name: norms_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.norms ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.norms_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: reagent_lot_statuses; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_lot_statuses (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.reagent_lot_statuses OWNER TO postgres;

--
-- Name: TABLE reagent_lot_statuses; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_lot_statuses IS 'Lifecycle status lookup table for physical laboratory reagent lots: 1 = ''Quarantined'' (pending incoming inspection or CoA verification), 2 = ''Active'' (approved for use in testing and production), 3 = ''Expired'' (past manufacturer expiration date, locked from usage), 4 = ''Depleted'' (inventory exhausted). Only lots in ''Active'' status can be consumed in measurement worksheets or used as ingredients in lab preparations.';


--
-- Name: COLUMN reagent_lot_statuses.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lot_statuses.id IS 'Primary key. Numeric identifier corresponding to the reagent lot status.';


--
-- Name: COLUMN reagent_lot_statuses.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lot_statuses.name IS 'Unique name of the lot status (''Quarantined'', ''Active'', ''Expired'', ''Depleted'').';


--
-- Name: reagent_lots; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_lots (
    control_code_id bigint NOT NULL,
    is_produced boolean DEFAULT false NOT NULL,
    produced_by_user_id bigint,
    status_id bigint DEFAULT 1 NOT NULL,
    quantity numeric NOT NULL,
    unit_id bigint,
    expiration_date date NOT NULL
);


ALTER TABLE public.reagent_lots OWNER TO postgres;

--
-- Name: TABLE reagent_lots; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_lots IS 'Core inventory table tracking physical containers and batches of chemical reagents, volumetric solutions, and standards in the laboratory. Each lot is identified by a control_code_id. Differentiates purchased vendor lots from in-house prepared solutions (is_produced). Enforces expiration date controls and stock balances.';


--
-- Name: COLUMN reagent_lots.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.control_code_id IS 'Primary key and foreign key referencing public.control_codes(id). Serves as the unique tracking lot identifier for this physical batch.';


--
-- Name: COLUMN reagent_lots.is_produced; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.is_produced IS 'Boolean flag distinguishing in-house prepared reagents (true) from commercially purchased supplier lots (false). When true, produced_by_user_id and ingredient relationships in reagent_production_lots are enabled.';


--
-- Name: COLUMN reagent_lots.produced_by_user_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.produced_by_user_id IS 'Foreign key referencing public.users(id) (nullable). The laboratory analyst who formulated or prepared the reagent solution. Populated only when is_produced is true.';


--
-- Name: COLUMN reagent_lots.status_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.status_id IS 'Foreign key referencing public.reagent_lot_statuses(id) (defaults to 1 = ''Quarantined''). Only lots in status 2 (''Active'') can be selected as worksheet consumables or production ingredients.';


--
-- Name: COLUMN reagent_lots.quantity; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.quantity IS 'Numeric stock quantity remaining in inventory (e.g., 500.0). Enforced to be non-negative on the client and server.';


--
-- Name: COLUMN reagent_lots.unit_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.unit_id IS 'Foreign key referencing public.units(id) (nullable). Specifies the unit of measurement for stock inventory (e.g., ''mL'', ''g'', ''L'').';


--
-- Name: COLUMN reagent_lots.expiration_date; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_lots.expiration_date IS 'Calendar date when the reagent lot expires. The system blocks using expired lots in analytical testing.';


--
-- Name: reagent_production_lots; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_production_lots (
    control_code_id bigint NOT NULL,
    ingredient_control_code_id bigint NOT NULL
);


ALTER TABLE public.reagent_production_lots OWNER TO postgres;

--
-- Name: TABLE reagent_production_lots; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_production_lots IS 'Genealogy / Bill of Materials (BOM) junction table tracking internal laboratory reagent preparation. Associates an in-house produced reagent lot with the parent ingredient reagent lots consumed in its preparation. In ProductionLotDialog.tsx, circular dependencies (selecting the lot itself as an ingredient) are strictly prevented, and only active lots (status_id = 2) are eligible for selection.';


--
-- Name: COLUMN reagent_production_lots.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_production_lots.control_code_id IS 'Primary key and foreign key referencing public.control_codes(id). Identifies the newly prepared/produced child reagent lot.';


--
-- Name: COLUMN reagent_production_lots.ingredient_control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_production_lots.ingredient_control_code_id IS 'Primary key and foreign key referencing public.control_codes(id). Identifies an active parent reagent lot consumed as an ingredient.';


--
-- Name: reagent_supplier_lot_cert_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_supplier_lot_cert_tests (
    control_code_id bigint NOT NULL,
    test_id bigint NOT NULL,
    value numeric NOT NULL,
    uncertainty_value numeric,
    coverage_factor_k numeric,
    traceability_statement text
);


ALTER TABLE public.reagent_supplier_lot_cert_tests OWNER TO postgres;

--
-- Name: TABLE reagent_supplier_lot_cert_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_supplier_lot_cert_tests IS 'Certified reference parameter values transcribed from manufacturer Certificates of Analysis (CoA) for Certified Reference Materials (CRMs). Enables strict metrological traceability under ISO 17034 and ISO/IEC 17025. When executing a worksheet with CRM-dependent parameters (tests.for_certified_reference = true), the analyst selects active values from this table via SelectCrmDialog.tsx.';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.control_code_id IS 'Primary key and foreign key referencing public.control_codes(id). Identifies the supplier CRM reagent lot.';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical property or analyte certified on the supplier CoA.';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.value IS 'Certified reference numerical value stated on the manufacturer CoA (e.g., 99.98% purity, 0.1002 N titer).';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.uncertainty_value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.uncertainty_value IS 'Stated expanded measurement uncertainty U from the manufacturer certificate (e.g., 0.05).';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.coverage_factor_k; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.coverage_factor_k IS 'Coverage factor k stated on the certificate (typically 2.0 for approx. 95% confidence interval).';


--
-- Name: COLUMN reagent_supplier_lot_cert_tests.traceability_statement; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lot_cert_tests.traceability_statement IS 'Formal metrological traceability text transcribed from the CoA (maximum 500 characters, e.g., ''Traceable to NIST SRM 84k'').';


--
-- Name: reagent_supplier_lots; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_supplier_lots (
    control_code_id bigint NOT NULL,
    supplier_id bigint NOT NULL,
    catalog_number character varying(50),
    manufacturer_lot_number character varying(50) NOT NULL,
    certificate_of_analysis_ref character varying(255),
    comments character varying(255),
    is_readonly boolean DEFAULT false NOT NULL,
    date_readonly timestamp with time zone
);


ALTER TABLE public.reagent_supplier_lots OWNER TO postgres;

--
-- Name: TABLE reagent_supplier_lots; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_supplier_lots IS 'Specialization table for commercially purchased reagent lots (reagent_lots where is_produced = false). Maintains manufacturer traceability, vendor catalog numbers, manufacturer batch numbers, and Certificate of Analysis (CoA) references. Locked into read-only mode once utilized in certified worksheets.';


--
-- Name: COLUMN reagent_supplier_lots.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.control_code_id IS 'Primary key and foreign key referencing public.control_codes(id) (and implicitly public.reagent_lots). Unique lot identifier.';


--
-- Name: COLUMN reagent_supplier_lots.supplier_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.supplier_id IS 'Foreign key referencing public.reagent_suppliers(id). Identifies the vendor or manufacturer who supplied the batch. In SupplierLotDialog.tsx, user can either select an existing supplier or input a new one, which creates a new supplier record.';


--
-- Name: COLUMN reagent_supplier_lots.catalog_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.catalog_number IS 'Vendor catalog or product article number (maximum 50 characters, e.g., ''1.00014.1000'').';


--
-- Name: COLUMN reagent_supplier_lots.manufacturer_lot_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.manufacturer_lot_number IS 'Original manufacturer production lot number printed on the container label (maximum 50 characters).';


--
-- Name: COLUMN reagent_supplier_lots.certificate_of_analysis_ref; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.certificate_of_analysis_ref IS 'Reference identifier, document number, or URL to the manufacturer''s Certificate of Analysis (maximum 255 characters).';


--
-- Name: COLUMN reagent_supplier_lots.comments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.comments IS 'Optional comments, container condition, or receiving notes (maximum 255 characters).';


--
-- Name: COLUMN reagent_supplier_lots.is_readonly; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.is_readonly IS 'Boolean lock flag (defaults to false). Automatically set to true when the lot is consumed in approved/submitted testing worksheets or quality certificates to guarantee immutable historical records.';


--
-- Name: COLUMN reagent_supplier_lots.date_readonly; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_supplier_lots.date_readonly IS 'Timestamp with time zone when the record was locked against modifications.';


--
-- Name: reagent_suppliers; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reagent_suppliers (
    id bigint NOT NULL,
    name character varying(100) NOT NULL
);


ALTER TABLE public.reagent_suppliers OWNER TO postgres;

--
-- Name: TABLE reagent_suppliers; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reagent_suppliers IS 'Catalog of external commercial vendors, manufacturers, and distributors of laboratory reagents, solvents, standards, and chemicals (e.g., ''Merck'', ''Sigma-Aldrich'', ''Fisher Scientific'', ''VWR''). Can be selected from an existing list or created on-the-fly during supplier lot entry in SupplierLotDialog.tsx.';


--
-- Name: COLUMN reagent_suppliers.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_suppliers.id IS 'Primary key. Unique 64-bit integer identifier for the reagent supplier.';


--
-- Name: COLUMN reagent_suppliers.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reagent_suppliers.name IS 'Unique name of the supplier company (up to 50 characters). Validated for uniqueness via ReagentsService.ValidateSupplierUniqueness.';


--
-- Name: reagent_suppliers_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.reagent_suppliers ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.reagent_suppliers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: reception_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reception_tests (
    reception_id bigint NOT NULL,
    test_id bigint NOT NULL
);


ALTER TABLE public.reception_tests OWNER TO postgres;

--
-- Name: TABLE reception_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reception_tests IS 'Many-to-many junction table recording the analytical tests assigned to a specific sample reception. For Certification receptions, populated automatically with all active tests from the material''s submitted specification; for Verification receptions, populated from user selection in VerificationDialog.tsx; for Category Verification, populated from category_tests in CategoryVerificationDialog.tsx.';


--
-- Name: COLUMN reception_tests.reception_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reception_tests.reception_id IS 'Primary key and foreign key referencing public.receptions(id). The sample reception receiving the test assignments.';


--
-- Name: COLUMN reception_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reception_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test scheduled to be performed on the sample.';


--
-- Name: reception_types; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reception_types (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.reception_types OWNER TO postgres;

--
-- Name: TABLE reception_types; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reception_types IS 'Lookup table defining the standard workflows for sample intake and laboratory login: 1 = ''Certification'' (full release testing against active material specification), 2 = ''Verification'' (custom test subset on an established material), 3 = ''Category Verification'' (ad-hoc testing of unlisted or experimental samples classified by category).';


--
-- Name: COLUMN reception_types.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reception_types.id IS 'Primary key. Numeric identifier of the reception type.';


--
-- Name: COLUMN reception_types.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reception_types.name IS 'Unique workflow title (''Certification'', ''Verification'', ''Category Verification''). Determines client dialog layout (CertificationDialog, VerificationDialog, or CategoryVerificationDialog) and backend test population logic.';


--
-- Name: receptions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.receptions (
    id bigint NOT NULL,
    type_id bigint NOT NULL,
    control_code_id bigint,
    material_name character varying(50),
    category_id bigint,
    is_submitted boolean DEFAULT false NOT NULL,
    user_submitted_id bigint,
    date_submitted timestamp with time zone,
    comments_submitted text,
    is_received boolean DEFAULT false NOT NULL,
    user_received_id bigint,
    date_received timestamp with time zone,
    comments_received text,
    is_rejected boolean DEFAULT false NOT NULL,
    user_rejected_id bigint,
    date_rejected timestamp with time zone,
    comments_rejected text
);


ALTER TABLE public.receptions OWNER TO postgres;

--
-- Name: TABLE receptions; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.receptions IS 'Laboratory sample intake, login, and chain-of-custody tracking table. Captures sample submission, laboratory physical receipt, or rejection. Drives subsequent measurement worksheet creation, testing report issuance, and certificate generation.';


--
-- Name: COLUMN receptions.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.id IS 'Primary key. Unique 64-bit integer identifier for the sample reception event.';


--
-- Name: COLUMN receptions.type_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.type_id IS 'Foreign key referencing public.reception_types(id). Specifies whether this reception represents Certification (1), Verification (2), or Category Verification (3).';


--
-- Name: COLUMN receptions.control_code_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.control_code_id IS 'Foreign key referencing public.control_codes(id) (nullable). Identifies the physical batch/lot being sampled. Mandatory for Certification and Verification receptions; NULL for Category Verification receptions.';


--
-- Name: COLUMN receptions.material_name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.material_name IS 'Free-text description of the sampled material (maximum 50 characters). Used exclusively for Category Verification receptions (type_id = 3) where the sample does not correspond to a formally registered catalog item in public.materials.';


--
-- Name: COLUMN receptions.category_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.category_id IS 'Foreign key referencing public.categories(id) (nullable). Classifies the sample under an established category for Category Verification receptions (type_id = 3). NULL for standard Certification and Verification receptions.';


--
-- Name: COLUMN receptions.is_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.is_submitted IS 'Boolean status flag. True indicates the sample reception request has been formally submitted by sampling/production personnel.';


--
-- Name: COLUMN receptions.user_submitted_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.user_submitted_id IS 'Foreign key referencing public.users(id) (nullable). The user who submitted the sample reception.';


--
-- Name: COLUMN receptions.date_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.date_submitted IS 'Timestamp with time zone when the sample reception was formally submitted.';


--
-- Name: COLUMN receptions.comments_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.comments_submitted IS 'Optional comments, delivery instructions, or sampling conditions noted by the submitter.';


--
-- Name: COLUMN receptions.is_received; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.is_received IS 'Boolean status flag. True indicates the laboratory has physically accepted the sample into custody. Setting this to true automatically marks control_codes.is_reception_received = true (ReceptionsService.ReceiveReception).';


--
-- Name: COLUMN receptions.user_received_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.user_received_id IS 'Foreign key referencing public.users(id) (nullable). The laboratory analyst who checked in and accepted the physical sample.';


--
-- Name: COLUMN receptions.date_received; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.date_received IS 'Timestamp with time zone when the laboratory physically received the sample.';


--
-- Name: COLUMN receptions.comments_received; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.comments_received IS 'Laboratory intake notes regarding sample integrity, packaging, seals, or temperature upon arrival.';


--
-- Name: COLUMN receptions.is_rejected; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.is_rejected IS 'Boolean status flag. True indicates the laboratory rejected the sample intake (e.g. broken seal, insufficient volume, incorrect storage temperature). A rejected reception cannot be received and requires a mandatory reason.';


--
-- Name: COLUMN receptions.user_rejected_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.user_rejected_id IS 'Foreign key referencing public.users(id) (nullable). The laboratory user who executed the sample rejection.';


--
-- Name: COLUMN receptions.date_rejected; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.date_rejected IS 'Timestamp with time zone when the sample was rejected.';


--
-- Name: COLUMN receptions.comments_rejected; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.receptions.comments_rejected IS 'Mandatory documented justification explaining why the sample was rejected by the laboratory.';


--
-- Name: receptions_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.control_codes ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.receptions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: receptions_id_seq1; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.receptions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.receptions_id_seq1
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: report_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.report_tests (
    report_id bigint NOT NULL,
    measurement_id bigint NOT NULL,
    test_id bigint NOT NULL,
    idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    uncertainty_value numeric,
    coverage_factor_k numeric
);


ALTER TABLE public.report_tests OWNER TO postgres;

--
-- Name: TABLE report_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.report_tests IS 'Analytical test results included in a formal testing report. Encapsulates measured values alongside calculated expanded measurement uncertainties (U) and coverage factors (k) in compliance with ISO/IEC 17025.';


--
-- Name: COLUMN report_tests.report_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.report_id IS 'Primary key and foreign key referencing public.reports(id). The parent testing report.';


--
-- Name: COLUMN report_tests.measurement_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.measurement_id IS 'Primary key and foreign key referencing public.measurements(id). The source worksheet from which the measurement was obtained.';


--
-- Name: COLUMN report_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test evaluated.';


--
-- Name: COLUMN report_tests.idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.idx IS 'Primary key. Determination replicate index (0 for scalar tests, 0..N for replicated arrays).';


--
-- Name: COLUMN report_tests.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.value IS 'Reported test value (numerical measurement or enum key).';


--
-- Name: COLUMN report_tests.uncertainty_value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.uncertainty_value IS 'Calculated expanded measurement uncertainty U = (value * relative_uncertainty_pct / 100), as established in test definitions. Defines the boundary of the measurement result at approximately 95% confidence.';


--
-- Name: COLUMN report_tests.coverage_factor_k; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.report_tests.coverage_factor_k IS 'Coverage factor k (typically 2.0) applied during uncertainty calculation.';


--
-- Name: reports; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.reports (
    id bigint NOT NULL,
    reception_id bigint NOT NULL,
    is_submitted boolean DEFAULT false NOT NULL,
    user_submitted_id bigint,
    date_submitted timestamp with time zone,
    comments_submitted text,
    report_replaced_id bigint,
    is_cancelled boolean DEFAULT false NOT NULL,
    user_cancelled_id bigint,
    date_cancelled timestamp with time zone,
    comments_cancelled text
);


ALTER TABLE public.reports OWNER TO postgres;

--
-- Name: TABLE reports; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.reports IS 'Formal analytical Testing Reports compiling completed laboratory measurements for a sample reception. Serves as the laboratory''s technical release document before final quality certification. Governed by formal submission, revision/replacement, and cancellation lifecycles with electronic signatures.';


--
-- Name: COLUMN reports.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.id IS 'Primary key. Unique 64-bit integer identifier for the testing report.';


--
-- Name: COLUMN reports.reception_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.reception_id IS 'Foreign key referencing public.receptions(id). The sample reception for which this test report is generated.';


--
-- Name: COLUMN reports.is_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.is_submitted IS 'Boolean status flag. True indicates the test report has been formally signed and submitted by authorized lab personnel. Submitting a report automatically transitions underlying measurements to read-only status.';


--
-- Name: COLUMN reports.user_submitted_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.user_submitted_id IS 'Foreign key referencing public.users(id) (nullable). The laboratory user who submitted the test report.';


--
-- Name: COLUMN reports.date_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.date_submitted IS 'Timestamp with time zone when the test report was submitted.';


--
-- Name: COLUMN reports.comments_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.comments_submitted IS 'Technical comments, summary of findings, or analytical caveats recorded at report submission.';


--
-- Name: COLUMN reports.report_replaced_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.report_replaced_id IS 'Foreign key referencing public.reports(id) (nullable). Points to the earlier report revision that this report replaces / amends.';


--
-- Name: COLUMN reports.is_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.is_cancelled IS 'Boolean status flag. True indicates the report was officially invalidated or cancelled.';


--
-- Name: COLUMN reports.user_cancelled_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.user_cancelled_id IS 'Foreign key referencing public.users(id) (nullable). The user who cancelled the test report.';


--
-- Name: COLUMN reports.date_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.date_cancelled IS 'Timestamp with time zone when the report was cancelled.';


--
-- Name: COLUMN reports.comments_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.reports.comments_cancelled IS 'Mandatory documented justification explaining why the test report was cancelled.';


--
-- Name: reports_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.reports ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.reports_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: sop_versions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sop_versions (
    id bigint NOT NULL,
    sop_id bigint NOT NULL,
    version_number character varying(20) NOT NULL,
    external_edms_id character varying(100),
    comments text,
    is_active boolean DEFAULT true NOT NULL,
    date_activated timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.sop_versions OWNER TO postgres;

--
-- Name: TABLE sop_versions; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.sop_versions IS 'Versioned document releases of Standard Operating Procedures (SOPs). Ensures compliance with document control guidelines by tracking active versus retired revisions and linking to external Electronic Document Management Systems (EDMS). Individual test measurements link to the exact sop_version_id in effect during execution.';


--
-- Name: COLUMN sop_versions.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.id IS 'Primary key. Unique 64-bit integer identifier for the SOP version revision.';


--
-- Name: COLUMN sop_versions.sop_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.sop_id IS 'Foreign key referencing public.sops(id). Identifies the parent SOP to which this revision belongs.';


--
-- Name: COLUMN sop_versions.version_number; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.version_number IS 'Revision string (maximum 20 characters, e.g., ''1.0'', ''2.3'', ''Rev C''). Unique per parent SOP.';


--
-- Name: COLUMN sop_versions.external_edms_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.external_edms_id IS 'External document management system identifier or hyperlink (maximum 100 characters) pointing to the controlled document PDF in the EDMS.';


--
-- Name: COLUMN sop_versions.comments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.comments IS 'Change control summary or revision history notes describing the updates introduced in this version.';


--
-- Name: COLUMN sop_versions.is_active; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.is_active IS 'Boolean flag indicating whether this specific SOP version is currently active and authorized for analytical testing. Worksheet sessions query active SOP versions for logging test execution methods.';


--
-- Name: COLUMN sop_versions.date_activated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sop_versions.date_activated IS 'Timestamp with time zone when this SOP version was officially authorized and released into production. Defaults to clock_timestamp().';


--
-- Name: sop_versions_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.sop_versions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.sop_versions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: sops; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sops (
    id bigint NOT NULL,
    doc_code character varying(50) NOT NULL,
    title character varying(150) NOT NULL,
    norm_id bigint,
    nr_ord bigint DEFAULT 0 NOT NULL,
    date_created timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE public.sops OWNER TO postgres;

--
-- Name: TABLE sops; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.sops IS 'Standard Operating Procedures (SOPs) defining laboratory test methods and testing protocols. Optionally linked to a parent norm (norms). In TestDialog.tsx, choosing a norm filters the SOP dropdown to show only SOPs that reference that norm.';


--
-- Name: COLUMN sops.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.id IS 'Primary key. Unique 64-bit integer identifier for the SOP.';


--
-- Name: COLUMN sops.doc_code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.doc_code IS 'Unique official SOP document code (maximum 50 characters, e.g., ''SOP-QC-MET-0042''). Validated for uniqueness via UniquenessChecker.';


--
-- Name: COLUMN sops.title; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.title IS 'Descriptive title of the standard operating procedure (up to 150 characters, e.g., ''Determination of Water Content by Karl Fischer Titration'').';


--
-- Name: COLUMN sops.norm_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.norm_id IS 'Foreign key referencing public.norms(id) (nullable). Identifies the governing compendial norm or pharmacopeia from which this SOP is derived.';


--
-- Name: COLUMN sops.nr_ord; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.nr_ord IS 'Numeric display and sequence ordering index (defaults to 0).';


--
-- Name: COLUMN sops.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.sops.date_created IS 'Timestamp with time zone when the SOP record was created. Defaults to clock_timestamp().';


--
-- Name: sops_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.sops ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.sops_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: specs; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.specs (
    id bigint NOT NULL,
    material_id bigint NOT NULL,
    is_submitted boolean DEFAULT false NOT NULL,
    user_submitted_id bigint,
    date_submitted timestamp with time zone,
    comments_submitted text,
    spec_replaced_id bigint,
    is_cancelled boolean DEFAULT false NOT NULL,
    user_cancelled_id bigint,
    date_cancelled timestamp with time zone,
    comments_cancelled text
);


ALTER TABLE public.specs OWNER TO postgres;

--
-- Name: TABLE specs; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.specs IS 'Product and material quality specifications. Defines release limits, compendial monographs, and acceptance criteria used to judge whether manufactured batches or raw material deliveries conform to registered quality standards. Governed by formal submission, replacement/revision, and cancellation lifecycles with electronic signatures.';


--
-- Name: COLUMN specs.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.id IS 'Primary key. Unique 64-bit integer identifier for the specification.';


--
-- Name: COLUMN specs.material_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.material_id IS 'Foreign key referencing public.materials(id). The material or product governed by this specification.';


--
-- Name: COLUMN specs.is_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.is_submitted IS 'Boolean status flag. True indicates the specification has been approved and activated for release testing. Only submitted and non-cancelled specifications are active for sample receptions and certificate generation.';


--
-- Name: COLUMN specs.user_submitted_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.user_submitted_id IS 'Foreign key referencing public.users(id) (nullable). The QC authority who approved and submitted the specification.';


--
-- Name: COLUMN specs.date_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.date_submitted IS 'Timestamp with time zone when the specification was officially activated.';


--
-- Name: COLUMN specs.comments_submitted; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.comments_submitted IS 'Regulatory remarks, change control numbers, or justification recorded at submission.';


--
-- Name: COLUMN specs.spec_replaced_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.spec_replaced_id IS 'Foreign key referencing public.specs(id) (nullable). Points to the previous specification version that this new revision supersedes.';


--
-- Name: COLUMN specs.is_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.is_cancelled IS 'Boolean status flag. True indicates this specification has been cancelled or retired.';


--
-- Name: COLUMN specs.user_cancelled_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.user_cancelled_id IS 'Foreign key referencing public.users(id) (nullable). The user who cancelled the specification.';


--
-- Name: COLUMN specs.date_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.date_cancelled IS 'Timestamp with time zone when the specification was cancelled.';


--
-- Name: COLUMN specs.comments_cancelled; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.specs.comments_cancelled IS 'Mandatory documented explanation explaining why the specification was cancelled.';


--
-- Name: spec_headers_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.specs ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.spec_headers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: spec_test_evals; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.spec_test_evals (
    id bigint NOT NULL,
    spec_id bigint NOT NULL,
    test_id bigint NOT NULL,
    key_idx integer DEFAULT 0 NOT NULL,
    value numeric NOT NULL,
    result numeric,
    expected_result numeric NOT NULL,
    is_match boolean DEFAULT false NOT NULL,
    note character varying(20)
);


ALTER TABLE public.spec_test_evals OWNER TO postgres;

--
-- Name: TABLE spec_test_evals; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.spec_test_evals IS 'Verification benchmark test cases for specification test conditions (spec_tests.condition). In SpecTestDialog.tsx, authors define test values and expected results (1=pass, 0=fail). The backend recalculates and verifies all cases to guarantee formula correctness before specification activation.';


--
-- Name: COLUMN spec_test_evals.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.id IS 'Primary key. Unique 64-bit integer identifier for the evaluation test row.';


--
-- Name: COLUMN spec_test_evals.spec_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.spec_id IS 'Foreign key referencing public.specs(id). The parent specification.';


--
-- Name: COLUMN spec_test_evals.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.test_id IS 'Foreign key referencing public.tests(id). The test being verified.';


--
-- Name: COLUMN spec_test_evals.key_idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.key_idx IS 'Foreign key component referencing public.spec_tests(spec_id, test_id, idx) and public.test_values(test_id, idx). Zero-based index identifying the specific test value definition.';


--
-- Name: COLUMN spec_test_evals.value; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.value IS 'Test input value passed into the specification condition expression.';


--
-- Name: COLUMN spec_test_evals.result; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.result IS 'Actual boolean result evaluated by the rule engine (1 for conforming, 0 for non-conforming).';


--
-- Name: COLUMN spec_test_evals.expected_result; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.expected_result IS 'Expected outcome (1 for pass, 0 for fail) defined by the specification author.';


--
-- Name: COLUMN spec_test_evals.is_match; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.is_match IS 'Boolean flag. True indicates result matches expected_result.';


--
-- Name: COLUMN spec_test_evals.note; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_test_evals.note IS 'Short descriptive note explaining the test scenario (maximum 20 characters, e.g., ''Lower limit fail'', ''Target pass'').';


--
-- Name: spec_test_evals_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.spec_test_evals ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.spec_test_evals_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: spec_tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.spec_tests (
    spec_id bigint NOT NULL,
    test_id bigint NOT NULL,
    key_idx integer DEFAULT 0 NOT NULL,
    condition character varying(255) NOT NULL,
    condition_note character varying(150) NOT NULL,
    use_uncertainty boolean DEFAULT false NOT NULL,
    test_frequency integer NOT NULL
);


ALTER TABLE public.spec_tests OWNER TO postgres;

--
-- Name: TABLE spec_tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.spec_tests IS 'Acceptance limits and testing criteria for each analytical test within a specification. Encapsulates executable boolean condition formulas, human-readable specification notes, testing frequency, and ISO/IEC 17025 measurement uncertainty guard-band evaluation rules.';


--
-- Name: COLUMN spec_tests.spec_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.spec_id IS 'Primary key and foreign key referencing public.specs(id). The parent specification.';


--
-- Name: COLUMN spec_tests.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test evaluated under this specification.';


--
-- Name: COLUMN spec_tests.key_idx; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.key_idx IS 'Primary key and foreign key component referencing public.test_values(test_id, idx). Zero-based index identifying the specific test value definition (0 for scalar/array tests, or the dictionary entry index for dictionary tests).';


--
-- Name: COLUMN spec_tests.condition; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.condition IS 'Executable boolean expression string (maximum 255 characters, e.g., ''[value] >= 98.0 && [value] <= 102.0'', ''[value] == 1''). Validated on blur in SpecTestDialog.tsx via SpecificationsService.ValidateCondition. Evaluated during certificate generation.';


--
-- Name: COLUMN spec_tests.condition_note; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.condition_note IS 'Human-readable specification limit text (maximum 150 characters, e.g., ''98.0% - 102.0%'', ''Clear colorless liquid'', ''NMT 0.5%''). Printed on analytical test reports and Quality Certificates.';


--
-- Name: COLUMN spec_tests.use_uncertainty; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.use_uncertainty IS 'Boolean flag implementing ISO/IEC 17025 / ILAC-G8 decision rules. When true, certificate evaluation takes expanded measurement uncertainty into account by verifying that both the lower bound [value - U] and upper bound [value + U] satisfy the condition.';


--
-- Name: COLUMN spec_tests.test_frequency; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.spec_tests.test_frequency IS 'Integer testing frequency rule (e.g., 1 indicates testing is performed on every batch; 5 indicates skip-lot testing every 5 batches).';


--
-- Name: test_equipments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.test_equipments (
    test_id bigint NOT NULL,
    equipment_id bigint NOT NULL
);


ALTER TABLE public.test_equipments OWNER TO postgres;

--
-- Name: TABLE test_equipments; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.test_equipments IS 'Many-to-many junction table associating laboratory test definitions with required or default equipment models (equipments). When creating a measurement worksheet, tests automatically identify eligible instruments based on these assignments.';


--
-- Name: COLUMN test_equipments.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_equipments.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test requiring instrument allocation.';


--
-- Name: COLUMN test_equipments.equipment_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_equipments.equipment_id IS 'Primary key and foreign key referencing public.equipments(id). The laboratory instrument authorized for executing this test.';


--
-- Name: test_reagents; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.test_reagents (
    test_id bigint NOT NULL,
    material_id bigint NOT NULL
);


ALTER TABLE public.test_reagents OWNER TO postgres;

--
-- Name: TABLE test_reagents; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.test_reagents IS 'Many-to-many junction table associating analytical tests with consumable chemical reagents or volumetric solutions (materials where is_reagent = true). Specifies which chemical reagents are consumed during test execution and drives reagent lot traceability on worksheets.';


--
-- Name: COLUMN test_reagents.test_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_reagents.test_id IS 'Primary key and foreign key referencing public.tests(id). The analytical test that consumes the reagent.';


--
-- Name: COLUMN test_reagents.material_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_reagents.material_id IS 'Primary key and foreign key referencing public.materials(id). The chemical reagent material required for this test.';


--
-- Name: test_structure_types; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.test_structure_types (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.test_structure_types OWNER TO postgres;

--
-- Name: TABLE test_structure_types; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.test_structure_types IS 'Lookup table defining test structure types (1 = scalar, 2 = array, 3 = dictionary).';


--
-- Name: test_values; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.test_values (
    test_id bigint NOT NULL,
    key_idx integer DEFAULT 0 NOT NULL,
    key character varying(50) NOT NULL,
    note character varying(20),
    type_id bigint NOT NULL,
    enums character varying(50)[],
    unit_id bigint,
    relative_uncertainty_pct numeric(5,2),
    default_coverage_factor_k numeric(3,1)
);


ALTER TABLE public.test_values OWNER TO postgres;

--
-- Name: COLUMN test_values.type_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_values.type_id IS 'Foreign key referencing public.value_types(id). Specifies whether results are stored as integer (1), real (2), boolean (3), or enum (4). Locked from editing if is_form_validated is true.';


--
-- Name: COLUMN test_values.enums; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_values.enums IS 'Discrete lookup choice options for enum-type analytical tests (value_types.id = 4). When creating a new enum test in TestDialog.tsx, the analyst must supply at least two unique items (parsed from enumListString by newline, comma, or semicolon). Individual items can be added or edited via TestEnumDialog.tsx.';


--
-- Name: COLUMN test_values.unit_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_values.unit_id IS 'Foreign key referencing public.units(id) (nullable). Identifies the default unit of measure associated with this test''s results.';


--
-- Name: COLUMN test_values.relative_uncertainty_pct; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_values.relative_uncertainty_pct IS 'Expanded relative measurement uncertainty percentage (NUMERIC(5,2), e.g., 3.00 for ±3.00%). Used by the reporting engine to calculate absolute expanded measurement uncertainty: U = (value * relative_uncertainty_pct / 100). Editable only when for_certification is true; automatically cleared to NULL when for_certification is false.';


--
-- Name: COLUMN test_values.default_coverage_factor_k; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.test_values.default_coverage_factor_k IS 'Default coverage factor k (NUMERIC(3,1), typically 2.0 corresponding to approximately 95% level of confidence under a normal distribution). Used in accordance with ISO/IEC 17025 and GUM (Guide to the Expression of Uncertainty in Measurement). Cleared to NULL when for_certification is false.';


--
-- Name: tests; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.tests (
    id bigint NOT NULL,
    code character varying(50) NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    structure_type_id bigint DEFAULT 1 NOT NULL,
    is_param boolean DEFAULT false NOT NULL,
    for_environmental_control boolean DEFAULT false NOT NULL,
    for_certification boolean DEFAULT false NOT NULL,
    for_certified_reference boolean DEFAULT false NOT NULL,
    norm_id bigint,
    norm_ref character varying(50),
    sop_id bigint,
    is_form_validated boolean DEFAULT false NOT NULL,
    date_form_validated timestamp with time zone,
    nr_ord bigint DEFAULT 0 NOT NULL,
    date_created timestamp with time zone NOT NULL,
    is_obsolete boolean DEFAULT false NOT NULL,
    date_obsolete timestamp with time zone,
    comments_obsolete text
);


ALTER TABLE public.tests OWNER TO postgres;

--
-- Name: TABLE tests; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.tests IS 'Master analytical test definition and calculation parameter dictionary. Defines physical, chemical, and biological tests, as well as intermediate variables used in formulas. Controls measurement data types, replicated array behavior, metrological uncertainty defaults, CRM requirements, norm/SOP method bindings, and validation immutability locks.';


--
-- Name: COLUMN tests.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.id IS 'Primary key. Unique 64-bit integer identifier for the test/parameter definition.';


--
-- Name: COLUMN tests.code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.code IS 'Unique identifier token (2 to 50 characters) used as a mathematical variable in QC formulas (e.g., ''assay'', ''lod_wt_loss'', ''ph_val''). Must conform to regex /^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$/ (starts with letter, ends with alphanumeric, only alphanumeric and single underscores). Locked from editing if is_form_validated is true to maintain formula AST parsing validity.';


--
-- Name: COLUMN tests.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.name IS 'Unique descriptive name of the test (3 to 50 characters, e.g., ''Assay by HPLC'', ''Loss on Drying'', ''pH at 25°C''). Locked from editing if is_form_validated is true.';


--
-- Name: COLUMN tests.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.description IS 'Extended explanatory text describing the test scope, analytical principle, or sampling preparation.';


--
-- Name: COLUMN tests.is_param; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.is_param IS 'Boolean flag designating this test as an intermediate calculation parameter or raw input (e.g. tare weight, sample mass, dilution factor) rather than a reportable specification test. In TestDialog.tsx, setting is_param to true resets and disables for_certification and for_certified_reference; when for_environmental_control is true, is_param is always set to true. Locked from editing if is_form_validated is true.';


--
-- Name: COLUMN tests.for_environmental_control; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.for_environmental_control IS 'Boolean flag designating this test for cleanroom and environmental monitoring (e.g., ambient temperature, relative humidity, air particulates). In TestDialog.tsx, enabling this flag enforces that is_param is always set to true, and resets for_certification and for_certified_reference to false.';


--
-- Name: COLUMN tests.for_certification; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.for_certification IS 'Boolean flag indicating that this is a critical specification test that must be reported on official Quality Certificates / Certificates of Analysis (COA). In TestDialog.tsx, checking this box automatically defaults relative_uncertainty_pct to 3.00% and default_coverage_factor_k to 2.0 (if null/0), and resets for_environmental_control and is_param to false. Unchecking it resets uncertainty fields to NULL.';


--
-- Name: COLUMN tests.for_certified_reference; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.for_certified_reference IS 'Boolean flag enforcing strict metrological traceability. When true, during worksheet execution (SelectCrmDialog.tsx), the analyst cannot manually type an arbitrary numeric value; they must select an active, certified value from a Certified Reference Material (CRM) inventory lot or prior CRM certificate. In TestDialog.tsx, enabling this flag resets and disables is_array, is_param, and for_environmental_control.';


--
-- Name: COLUMN tests.norm_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.norm_id IS 'Foreign key referencing public.norms(id) (nullable). Identifies the governing compendial standard. In TestDialog.tsx, selecting a norm filters available SOPs to those belonging to that norm, and clearing the norm resets norm_ref to NULL, sop_id to NULL, and empties the SOP list.';


--
-- Name: COLUMN tests.norm_ref; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.norm_ref IS 'Textual citation (maximum 50 characters) identifying the exact clause, section, or monograph within the governing norm (e.g., ''Ph. Eur. 2.2.3'', ''USP <621>''). Enabled in TestDialog.tsx only when norm_id is selected.';


--
-- Name: COLUMN tests.sop_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.sop_id IS 'Foreign key referencing public.sops(id) (nullable). Links the test definition to its approved operating procedure. Filtered by norm_id in the client UI.';


--
-- Name: COLUMN tests.is_form_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.is_form_validated IS 'Boolean validation lock. Automatically set to true by FormsService.ValidateForm when any form containing this test is validated and approved. Once true, the client UI disables and server rejects edits to test name, code, type_id, and is_array to guarantee that validated mathematical formulas and calculation ASTs do not become corrupt or broken.';


--
-- Name: COLUMN tests.date_form_validated; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.date_form_validated IS 'Timestamp with time zone when the test definition was locked following form validation approval.';


--
-- Name: COLUMN tests.nr_ord; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.nr_ord IS 'Default numeric presentation and sorting order index (defaults to 0) used when displaying tests in tables and reports.';


--
-- Name: COLUMN tests.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.date_created IS 'Timestamp with time zone when the test was originally registered.';


--
-- Name: COLUMN tests.is_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.is_obsolete IS 'Soft-deletion flag. Under GxP requirements, test definitions cannot be physically removed if referenced in historical worksheets, specifications, or certificates. When true, hides the test from new templates and specifications.';


--
-- Name: COLUMN tests.date_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.date_obsolete IS 'Timestamp with time zone when the test was decommissioned. Cleared to NULL if reactivated.';


--
-- Name: COLUMN tests.comments_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.tests.comments_obsolete IS 'Documented reason recorded when deactivating the test definition. Cleared to NULL if reactivated.';


--
-- Name: tests_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.tests ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.tests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: units; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.units (
    id bigint NOT NULL,
    name character varying(50) NOT NULL,
    description text,
    date_created timestamp with time zone NOT NULL
);


ALTER TABLE public.units OWNER TO postgres;

--
-- Name: TABLE units; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.units IS 'Lookup catalog of units of measurement (UOM) utilized across analytical test definitions, laboratory equipment, chemical reagents, and parameter calculations (e.g., ''mg'', ''mL'', ''g/cm3'', ''%'', ''pH'', ''°C'', ''rpm'', ''AU'').';


--
-- Name: COLUMN units.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.units.id IS 'Primary key. Unique 64-bit integer identifier for the measurement unit.';


--
-- Name: COLUMN units.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.units.name IS 'Unique symbol or name of the unit of measure (maximum 50 characters, e.g., ''mg/kg'', ''mPa.s'', ''Abs''). Displayed alongside test inputs, results, and specification notes.';


--
-- Name: COLUMN units.description; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.units.description IS 'Full descriptive name or context for the measurement unit (e.g., ''Milligrams per kilogram'', ''Degrees Celsius'').';


--
-- Name: COLUMN units.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.units.date_created IS 'Timestamp with time zone when the measurement unit record was created in the system.';


--
-- Name: units_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.units ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.units_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.users (
    id bigint NOT NULL,
    tag character varying(12) NOT NULL,
    code character varying(3) NOT NULL,
    email character varying(50) NOT NULL,
    first_name character varying(50),
    last_name character varying(50),
    is_admin boolean DEFAULT false NOT NULL,
    is_lab_pers boolean DEFAULT false NOT NULL,
    is_qc_pers boolean DEFAULT false NOT NULL,
    password_hash text,
    password_salt text,
    must_change_password boolean DEFAULT false NOT NULL,
    date_password_changed timestamp with time zone,
    failed_login_attempts integer DEFAULT 0 NOT NULL,
    is_locked boolean DEFAULT false NOT NULL,
    lock_expiration timestamp with time zone,
    session_id character varying(255),
    date_session_created timestamp with time zone,
    date_session_expire timestamp with time zone,
    refresh_token character varying,
    date_created timestamp with time zone NOT NULL,
    is_obsolete boolean DEFAULT false NOT NULL,
    date_obsolete timestamp with time zone,
    comments_obsolete text
);


ALTER TABLE public.users OWNER TO postgres;

--
-- Name: TABLE users; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.users IS 'User accounts and role-based access control table for laboratory personnel, QC managers, and system administrators. Maintains authentication credentials, session tracking, account security (lockout, password expiration), and soft-deletion status for GxP auditability.';


--
-- Name: COLUMN users.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.id IS 'Primary key. Unique 64-bit integer identifier for each laboratory system user.';


--
-- Name: COLUMN users.tag; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.tag IS 'Unique user login username/handle (3 to 12 characters). Enforced by client regex /^[a-z][a-z0-9_]*[a-z0-9]$/ (must start with a lowercase letter, end with alphanumeric, contain only lowercase letters, digits, or underscores). Used for authentication and audit log displays.';


--
-- Name: COLUMN users.code; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.code IS 'Unique 2 to 3 uppercase alphanumeric identifier (regex /^[A-Z][A-Z0-9]*$/) representing the user''s initials. Displayed on compact laboratory worksheets, test result tags, and sample labels.';


--
-- Name: COLUMN users.email; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.email IS 'Unique email address of the user (maximum 50 characters). Validated via standard email format rules.';


--
-- Name: COLUMN users.first_name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.first_name IS 'User''s given first name (maximum 50 characters).';


--
-- Name: COLUMN users.last_name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.last_name IS 'User''s family/surname (maximum 50 characters).';


--
-- Name: COLUMN users.is_admin; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.is_admin IS 'Boolean role flag. When true, grants full administrative privileges including user management, role assignments, system settings, and master data configuration.';


--
-- Name: COLUMN users.is_lab_pers; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.is_lab_pers IS 'Boolean role flag. When true, identifies the user as Laboratory Personnel, granting authorization to execute sample receptions, input raw measurement readings, prepare reagent lots, and operate worksheets.';


--
-- Name: COLUMN users.is_qc_pers; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.is_qc_pers IS 'Boolean role flag. When true, identifies the user as Quality Control Personnel, granting authorization to review, validate, and approve forms, specifications, testing reports, and official quality certificates.';


--
-- Name: COLUMN users.password_hash; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.password_hash IS 'Secure cryptographic salted hash of the user''s authentication password.';


--
-- Name: COLUMN users.password_salt; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.password_salt IS 'Cryptographic salt value applied during password hashing to prevent rainbow table attacks.';


--
-- Name: COLUMN users.must_change_password; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.must_change_password IS 'Boolean flag forcing the user to update their password upon next login. Automatically set to true when an administrator creates a user account or executes an administrative password reset via ResetPasswordDialog.tsx.';


--
-- Name: COLUMN users.date_password_changed; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.date_password_changed IS 'Timestamp with time zone when the user''s password was last modified. Used for password aging policies.';


--
-- Name: COLUMN users.failed_login_attempts; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.failed_login_attempts IS 'Integer counter tracking consecutive failed login attempts. Reset to 0 upon successful login; used to trigger temporary or administrative account lockout after exceeding maximum allowed thresholds.';


--
-- Name: COLUMN users.is_locked; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.is_locked IS 'Boolean flag indicating whether the account is currently locked against login attempts due to repeated authentication failures or manual administrative suspension.';


--
-- Name: COLUMN users.lock_expiration; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.lock_expiration IS 'Timestamp with time zone indicating when the temporary account lockout expires and authentication attempts may resume.';


--
-- Name: COLUMN users.session_id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.session_id IS 'Unique GUID string representing the user''s active session. Stored in the secure HTTP cookie ''QCLabSession_{tenantTag}''. Cleared (set to NULL) upon explicit logout, session expiration, password reset, or account deactivation.';


--
-- Name: COLUMN users.date_session_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.date_session_created IS 'Timestamp with time zone when the current session_id was generated upon successful login.';


--
-- Name: COLUMN users.date_session_expire; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.date_session_expire IS 'Timestamp with time zone when the current session_id expires (typically 12 hours from generation). Checked by SessionAuthMiddleware.';


--
-- Name: COLUMN users.refresh_token; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.refresh_token IS 'Cryptographic refresh token string used for renewing API sessions.';


--
-- Name: COLUMN users.date_created; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.date_created IS 'Timestamp with time zone when the user profile was originally registered in the system.';


--
-- Name: COLUMN users.is_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.is_obsolete IS 'Soft-deletion flag. Under GxP and 21 CFR Part 11 regulations, user records cannot be physically deleted because they are referenced across audit trails, electronic signatures, and test worksheets. True indicates the user is deactivated.';


--
-- Name: COLUMN users.date_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.date_obsolete IS 'Timestamp with time zone when the user was marked obsolete / deactivated. Cleared to NULL if reactivated.';


--
-- Name: COLUMN users.comments_obsolete; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.users.comments_obsolete IS 'Mandatory documented explanation recorded when deactivating the user profile. Cleared to NULL if reactivated.';


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.users ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: value_types; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.value_types (
    id bigint NOT NULL,
    name character varying(50) NOT NULL
);


ALTER TABLE public.value_types OWNER TO postgres;

--
-- Name: TABLE value_types; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.value_types IS 'Static foundational reference table defining data types supported for analytical tests and formula parameters: 1 = ''integer'' (whole numbers), 2 = ''real'' (floating point / decimal numbers), 3 = ''boolean'' (binary pass/fail / true/false), 4 = ''enum'' (discrete selection options defined in test_enums).';


--
-- Name: COLUMN value_types.id; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.value_types.id IS 'Primary key. Unique identifier corresponding to the primitive value type enumeration.';


--
-- Name: COLUMN value_types.name; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON COLUMN public.value_types.name IS 'Unique name of the data type (''integer'', ''real'', ''boolean'', ''enum''). Used by the UI to dynamically render appropriate input controls (number input, checkbox/toggle, or select dropdown) and by the QCFormula engine for type inference.';


--
-- Name: value_types_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.value_types ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.value_types_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Data for Name: audit_logs; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (1, 'measurements', '{"id": 69}', 'INSERT', NULL, '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": false, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": null, "reception_id": 37, "date_readonly": null, "date_reported": null, "user_created_id": 1, "user_updated_id": null, "user_reported_id": null, "use_default_equipment": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:28.994707+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (2, 'measurements', '{"id": 69}', 'UPDATE', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": false, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": null, "reception_id": 37, "date_readonly": null, "date_reported": null, "user_created_id": 1, "user_updated_id": null, "user_reported_id": null, "use_default_equipment": true}', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": false, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": "2026-12-18T23:23:29.033123+02:00", "reception_id": 37, "date_readonly": null, "date_reported": null, "user_created_id": 1, "user_updated_id": 1, "user_reported_id": null, "use_default_equipment": true}', '{date_updated,user_updated_id}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.053488+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (3, 'measurement_params', '{"idx": 0, "form_id": 27, "test_id": 78, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 5015, "form_id": 27, "test_id": 78, "date_created": "2026-12-18T23:23:29.144376+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.188138+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (4, 'measurement_params', '{"idx": 0, "form_id": 27, "test_id": 96, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0.10, "form_id": 27, "test_id": 96, "date_created": "2026-12-18T23:23:29.165969+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.193352+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (5, 'measurement_params', '{"idx": 0, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165588+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.197199+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (6, 'measurement_params', '{"idx": 1, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 250, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165712+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.200804+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (7, 'measurement_params', '{"idx": 2, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 2000, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165735+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.204362+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (8, 'measurement_params', '{"idx": 3, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 3500, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165752+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.208099+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (9, 'measurement_params', '{"idx": 4, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 4510, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165767+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.209531+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (10, 'measurement_params', '{"idx": 5, "form_id": 27, "test_id": 171, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 5, "value": 5010, "form_id": 27, "test_id": 171, "date_created": "2026-12-18T23:23:29.165784+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.21085+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (11, 'measurement_params', '{"idx": 0, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165808+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.212128+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (12, 'measurement_params', '{"idx": 1, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 250, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165822+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.213401+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (13, 'measurement_params', '{"idx": 2, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 1750, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165836+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.214672+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (14, 'measurement_params', '{"idx": 3, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 1500, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165852+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.216658+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (15, 'measurement_params', '{"idx": 4, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 1010, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165866+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.218125+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (16, 'measurement_params', '{"idx": 5, "form_id": 27, "test_id": 172, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 5, "value": 500, "form_id": 27, "test_id": 172, "date_created": "2026-12-18T23:23:29.165879+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.219648+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (17, 'measurement_params', '{"idx": 0, "form_id": 27, "test_id": 173, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 100, "form_id": 27, "test_id": 173, "date_created": "2026-12-18T23:23:29.165892+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.220998+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (18, 'measurement_params', '{"idx": 1, "form_id": 27, "test_id": 173, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 95, "form_id": 27, "test_id": 173, "date_created": "2026-12-18T23:23:29.16591+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.222297+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (19, 'measurement_params', '{"idx": 2, "form_id": 27, "test_id": 173, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 60, "form_id": 27, "test_id": 173, "date_created": "2026-12-18T23:23:29.165928+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.223598+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (20, 'measurement_params', '{"idx": 3, "form_id": 27, "test_id": 173, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 30, "form_id": 27, "test_id": 173, "date_created": "2026-12-18T23:23:29.165941+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.225134+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (21, 'measurement_params', '{"idx": 4, "form_id": 27, "test_id": 173, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 10.1, "form_id": 27, "test_id": 173, "date_created": "2026-12-18T23:23:29.165955+02:00", "date_updated": null, "measurement_id": 69, "user_created_id": 1, "user_updated_id": null, "is_conforming_condition": true, "certified_reference_certificate_id": null, "certified_reference_control_code_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:29.226528+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (22, 'measurements', '{"id": 69}', 'UPDATE', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": false, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": "2026-12-18T23:23:29.033123+02:00", "reception_id": 37, "date_readonly": null, "date_reported": null, "user_created_id": 1, "user_updated_id": 1, "user_reported_id": null, "use_default_equipment": true}', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": true, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": "2026-12-18T23:23:29.033123+02:00", "reception_id": 37, "date_readonly": null, "date_reported": "2026-12-18T23:23:37.786211+02:00", "user_created_id": 1, "user_updated_id": 1, "user_reported_id": 1, "use_default_equipment": true}', '{is_reported,date_reported,user_reported_id}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:23:37.818991+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (23, 'reports', '{"id": 43}', 'INSERT', NULL, '{"id": 43, "is_cancelled": false, "is_submitted": true, "reception_id": 37, "date_cancelled": null, "date_submitted": "2026-12-18T23:49:22.9149+02:00", "user_cancelled_id": null, "user_submitted_id": 1, "comments_cancelled": null, "comments_submitted": "Pellentesque malesuada nulla a mi. Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.", "report_replaced_id": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.124524+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (40, 'certificate_tests', '{"idx": 0, "test_id": 96, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0.10, "test_id": 96, "note_spec": "<= 0.30", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.473917+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (24, 'measurements', '{"id": 69}', 'UPDATE', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": false, "is_reported": true, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": "2026-12-18T23:23:29.033123+02:00", "reception_id": 37, "date_readonly": null, "date_reported": "2026-12-18T23:23:37.786211+02:00", "user_created_id": 1, "user_updated_id": 1, "user_reported_id": 1, "use_default_equipment": true}', '{"id": 69, "form_id": 27, "comments": null, "is_readonly": true, "is_reported": true, "date_created": "2026-12-18T23:23:28.931197+02:00", "date_updated": "2026-12-18T23:23:29.033123+02:00", "reception_id": 37, "date_readonly": "2026-12-18T23:49:23.20312+02:00", "date_reported": "2026-12-18T23:23:37.786211+02:00", "user_created_id": 1, "user_updated_id": 1, "user_reported_id": 1, "use_default_equipment": true}', '{is_readonly,date_readonly}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.228135+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (25, 'report_tests', '{"idx": 0, "test_id": 78, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 5015, "test_id": 78, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.234028+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (26, 'report_tests', '{"idx": 0, "test_id": 96, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0.10, "test_id": 96, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.23775+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (27, 'report_tests', '{"idx": 0, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 0, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.241247+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (28, 'report_tests', '{"idx": 1, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 250, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.244591+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (29, 'report_tests', '{"idx": 2, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 1750, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.247941+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (30, 'report_tests', '{"idx": 3, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 1500, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.251301+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (31, 'report_tests', '{"idx": 4, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 1010, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.252617+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (32, 'report_tests', '{"idx": 5, "test_id": 172, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 5, "value": 500, "test_id": 172, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.253818+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (33, 'report_tests', '{"idx": 0, "test_id": 173, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 100, "test_id": 173, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.254939+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (34, 'report_tests', '{"idx": 1, "test_id": 173, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 95, "test_id": 173, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.256036+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (35, 'report_tests', '{"idx": 2, "test_id": 173, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 60, "test_id": 173, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.257123+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (36, 'report_tests', '{"idx": 3, "test_id": 173, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 30, "test_id": 173, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.259055+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (37, 'report_tests', '{"idx": 4, "test_id": 173, "report_id": 43, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 10.1, "test_id": 173, "report_id": 43, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.260178+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (38, 'certificates', '{"id": 23}', 'INSERT', NULL, '{"id": 23, "spec_id": 33, "is_cancelled": false, "is_submitted": false, "date_cancelled": null, "date_submitted": "2026-12-18T23:49:23.348809+02:00", "control_code_id": 453, "user_cancelled_id": null, "user_submitted_id": 1, "comments_cancelled": null, "comments_submitted": null, "is_conforming_spec": false, "certificate_replaced_id": null, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.3885+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (39, 'certificate_tests', '{"idx": 0, "test_id": 78, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 5015, "test_id": 78, "note_spec": ">= 5000.0", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.469273+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (41, 'certificate_tests', '{"idx": 0, "test_id": 173, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 0, "value": 100, "test_id": 173, "note_spec": "== 100", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.478047+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (42, 'certificate_tests', '{"idx": 1, "test_id": 173, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 1, "value": 95, "test_id": 173, "note_spec": ">= 90 and <= 100", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.48199+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (43, 'certificate_tests', '{"idx": 2, "test_id": 173, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 2, "value": 60, "test_id": 173, "note_spec": ">= 40 and <= 65", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.485822+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (44, 'certificate_tests', '{"idx": 3, "test_id": 173, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 3, "value": 30, "test_id": 173, "note_spec": ">= 15 and <= 35", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.489826+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (45, 'certificate_tests', '{"idx": 4, "test_id": 173, "report_id": 43, "certificate_id": 23, "measurement_id": 69}', 'INSERT', NULL, '{"idx": 4, "value": 10.1, "test_id": 173, "note_spec": ">= 2.0 and <= 12.0", "report_id": 43, "test_count": 1, "certificate_id": 23, "measurement_id": 69, "coverage_factor_k": null, "uncertainty_value": null, "is_conforming_spec": true, "is_conforming_uncertainty": true}', '{}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.49128+02', '::1');
INSERT INTO public.audit_logs OVERRIDING SYSTEM VALUE VALUES (46, 'certificates', '{"id": 23}', 'UPDATE', '{"id": 23, "spec_id": 33, "is_cancelled": false, "is_submitted": false, "date_cancelled": null, "date_submitted": "2026-12-18T23:49:23.348809+02:00", "control_code_id": 453, "user_cancelled_id": null, "user_submitted_id": 1, "comments_cancelled": null, "comments_submitted": null, "is_conforming_spec": false, "certificate_replaced_id": null, "is_conforming_uncertainty": true}', '{"id": 23, "spec_id": 33, "is_cancelled": false, "is_submitted": true, "date_cancelled": null, "date_submitted": "2026-12-18T23:49:23.613743+02:00", "control_code_id": 453, "user_cancelled_id": null, "user_submitted_id": 1, "comments_cancelled": null, "comments_submitted": "Pellentesque malesuada nulla a mi. Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.", "is_conforming_spec": true, "certificate_replaced_id": null, "is_conforming_uncertainty": true}', '{is_submitted,date_submitted,comments_submitted,is_conforming_spec}', 1, 'Operation performed via QCLab system API', '2026-12-18 23:49:23.658885+02', '::1');


--
-- Data for Name: categories; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (1, 'Category A', 'CA', 'Description for Category A', '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (2, 'Category B', 'CB', 'Description for Category B', '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (3, 'Category C', 'CC', 'Description for Category C', '2026-01-23 22:46:06.788548+02', true, '2026-01-23 22:46:55.808578+02', 'Some explanations ...');
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (4, 'Concrete', 'CT', 'Description of concrete category', '2026-07-06 15:15:53.81626+03', false, NULL, NULL);
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (5, 'Wastewater Effluent', 'WE', 'Occaecati iusto explicabo excepturi beatae quibusdam', '2026-07-07 20:17:49.175189+03', false, NULL, NULL);
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (6, 'Citric Acid Anhydrous', 'CAA', 'Officia dignissimos tempora commodi', '2026-07-11 18:43:20.158588+03', false, NULL, NULL);
INSERT INTO public.categories OVERRIDING SYSTEM VALUE VALUES (7, 'Pavement Cors', 'PC', 'Commodi ratione vero dicta maxime', '2026-07-11 23:12:38.364789+03', false, NULL, NULL);


--
-- Data for Name: category_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.category_tests VALUES (2, 2);
INSERT INTO public.category_tests VALUES (2, 4);
INSERT INTO public.category_tests VALUES (1, 1);
INSERT INTO public.category_tests VALUES (1, 3);
INSERT INTO public.category_tests VALUES (1, 4);
INSERT INTO public.category_tests VALUES (3, 1);
INSERT INTO public.category_tests VALUES (3, 2);
INSERT INTO public.category_tests VALUES (3, 5);
INSERT INTO public.category_tests VALUES (3, 28);
INSERT INTO public.category_tests VALUES (3, 37);
INSERT INTO public.category_tests VALUES (3, 45);
INSERT INTO public.category_tests VALUES (4, 51);
INSERT INTO public.category_tests VALUES (4, 52);
INSERT INTO public.category_tests VALUES (5, 55);
INSERT INTO public.category_tests VALUES (5, 56);
INSERT INTO public.category_tests VALUES (5, 57);
INSERT INTO public.category_tests VALUES (6, 62);
INSERT INTO public.category_tests VALUES (6, 63);
INSERT INTO public.category_tests VALUES (6, 64);
INSERT INTO public.category_tests VALUES (6, 65);
INSERT INTO public.category_tests VALUES (7, 66);
INSERT INTO public.category_tests VALUES (7, 72);
INSERT INTO public.category_tests VALUES (7, 73);
INSERT INTO public.category_tests VALUES (7, 74);
INSERT INTO public.category_tests VALUES (7, 75);
INSERT INTO public.category_tests VALUES (7, 76);
INSERT INTO public.category_tests VALUES (5, 105);
INSERT INTO public.category_tests VALUES (5, 143);


--
-- Data for Name: certificate_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.certificate_tests VALUES (6, 25, 39, 3, 0, 150, NULL, NULL, true, true, '> 100', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 39, 4, 0, 600.5, NULL, NULL, true, true, '< 1000', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 3, 0, 454.34, NULL, NULL, true, true, '> 100', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 28, 0, 175.5, NULL, NULL, true, true, '<= 50 or > 100', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 37, 0, 111, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 37, 1, 333, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 37, 2, 444, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (6, 25, 46, 38, 0, 3, NULL, NULL, true, true, '''Item KB'' or ''Item KC''', 1);
INSERT INTO public.certificate_tests VALUES (7, 26, 47, 28, 0, 252.4, NULL, NULL, true, true, '<= 50 or > 100', 1);
INSERT INTO public.certificate_tests VALUES (7, 26, 47, 37, 0, 222, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (7, 26, 47, 37, 1, 333, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (7, 26, 47, 38, 0, 3, NULL, NULL, true, true, '''Item KB'' or ''Item KC''', 1);
INSERT INTO public.certificate_tests VALUES (7, 25, 39, 3, 0, 150, NULL, NULL, true, true, '> 100', 2);
INSERT INTO public.certificate_tests VALUES (7, 25, 39, 4, 0, 600.5, NULL, NULL, true, true, '< 1000', 2);
INSERT INTO public.certificate_tests VALUES (7, 25, 46, 3, 0, 454.34, NULL, NULL, true, true, '> 100', 2);
INSERT INTO public.certificate_tests VALUES (8, 25, 39, 4, 0, 600.5, NULL, NULL, true, true, '< 1000', 3);
INSERT INTO public.certificate_tests VALUES (8, 28, 48, 28, 0, 192.6, NULL, NULL, true, true, '<= 50 or > 100', 1);
INSERT INTO public.certificate_tests VALUES (8, 28, 48, 37, 0, 333, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (8, 28, 48, 37, 1, 444, NULL, NULL, true, true, '> 100 and <= 500', 1);
INSERT INTO public.certificate_tests VALUES (8, 28, 48, 38, 0, 2, NULL, NULL, true, true, '''Item KB'' or ''Item KC''', 1);
INSERT INTO public.certificate_tests VALUES (8, 28, 49, 3, 0, 862.4, NULL, NULL, true, true, '> 100', 1);
INSERT INTO public.certificate_tests VALUES (9, 29, 54, 51, 0, 44.4, NULL, NULL, true, true, '>= 40', 1);
INSERT INTO public.certificate_tests VALUES (9, 29, 54, 52, 0, 2, NULL, NULL, true, true, '>= 1.75 and <= 2.10', 1);
INSERT INTO public.certificate_tests VALUES (10, 30, 55, 55, 0, 25, NULL, NULL, true, true, '<= 30', 1);
INSERT INTO public.certificate_tests VALUES (10, 30, 55, 56, 0, 3.27, NULL, NULL, true, true, '<= 5', 1);
INSERT INTO public.certificate_tests VALUES (10, 30, 55, 57, 0, 4, NULL, NULL, true, true, '>= 3 and <= 20', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 62, 0, 0.4, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 62, 1, 0.38, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 62, 2, 0.42, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 62, 3, 0.44, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 62, 4, 0.36, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 63, 0, 0.4, NULL, NULL, true, true, '<= 0.50', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 64, 0, 0.032, NULL, NULL, true, true, '<= 0.050', 1);
INSERT INTO public.certificate_tests VALUES (11, 31, 56, 65, 0, 5, NULL, NULL, true, true, '>= 3 and <= 5', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 66, 0, 52.1, NULL, NULL, true, true, '>= 45.0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 66, 1, 49.5, NULL, NULL, true, true, '>= 45.0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 66, 2, 50.8, NULL, NULL, true, true, '>= 45.0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 66, 3, 51.6, NULL, NULL, true, true, '>= 45.0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 72, 0, 51.0, NULL, NULL, true, true, '>= 50.0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 73, 0, 2.312, NULL, NULL, true, true, '>= 0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 73, 1, 2.298, NULL, NULL, true, true, '>= 0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 73, 2, 2.325, NULL, NULL, true, true, '>= 0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 73, 3, 2.305, NULL, NULL, true, true, '>= 0', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 74, 0, 0.47, NULL, NULL, true, true, '<= 1.30', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 75, 0, 4, NULL, NULL, true, true, '>= 3', 1);
INSERT INTO public.certificate_tests VALUES (12, 32, 57, 76, 0, 93.9, NULL, NULL, true, true, '>= 92.0 and <= 97.0', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 78, 0, 5015, NULL, NULL, true, true, '>= 5000.0', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 91, 0, 100, NULL, NULL, true, true, '== 100', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 92, 0, 95, NULL, NULL, true, true, '>= 90 and <= 100', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 93, 0, 60, NULL, NULL, true, true, '>= 40 and <= 65', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 94, 0, 30, NULL, NULL, true, true, '>= 15 and <= 35', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 95, 0, 10.1, NULL, NULL, true, true, '>= 2.0 and <= 12.0', 1);
INSERT INTO public.certificate_tests VALUES (13, 33, 58, 96, 0, 0.10, NULL, NULL, true, true, '<= 0.30', 1);
INSERT INTO public.certificate_tests VALUES (14, 34, 59, 112, 0, 0.099703, NULL, NULL, true, true, '>= 0.0950 and <= 0.1050', 1);
INSERT INTO public.certificate_tests VALUES (15, 35, 60, 135, 0, 0.0417, NULL, NULL, true, true, '>= 0.04117 and <= 0.04217', 1);
INSERT INTO public.certificate_tests VALUES (16, 36, 61, 105, 0, 96.2, NULL, NULL, true, true, '<= 125.0', 1);
INSERT INTO public.certificate_tests VALUES (17, 37, 62, 149, 0, 0.099703, NULL, NULL, true, true, '>= 0.0950 and <= 0.1050', 1);
INSERT INTO public.certificate_tests VALUES (18, 38, 63, 105, 0, 95.7, NULL, NULL, true, true, '<= 125.0', 1);
INSERT INTO public.certificate_tests VALUES (19, 39, 65, 155, 0, 0.0250, NULL, NULL, true, true, '>= 0.0245 and <= 0.0255', 1);
INSERT INTO public.certificate_tests VALUES (20, 40, 66, 156, 0, 0.05, NULL, NULL, true, true, '<= 0.10', 1);
INSERT INTO public.certificate_tests VALUES (21, 41, 64, 157, 0, 18.40, NULL, NULL, true, true, '>= 6.00', 1);
INSERT INTO public.certificate_tests VALUES (22, 42, 68, 51, 0, 44.4, NULL, NULL, true, true, '>= 40.0', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 78, 0, 5015, NULL, NULL, true, true, '>= 5000.0', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 96, 0, 0.10, NULL, NULL, true, true, '<= 0.30', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 173, 0, 100, NULL, NULL, true, true, '== 100', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 173, 1, 95, NULL, NULL, true, true, '>= 90 and <= 100', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 173, 2, 60, NULL, NULL, true, true, '>= 40 and <= 65', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 173, 3, 30, NULL, NULL, true, true, '>= 15 and <= 35', 1);
INSERT INTO public.certificate_tests VALUES (23, 43, 69, 173, 4, 10.1, NULL, NULL, true, true, '>= 2.0 and <= 12.0', 1);


--
-- Data for Name: certificates; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (6, 34, 11, true, true, true, 1, '2025-12-13 18:17:42.218999+02', 'All testing results are according to specification
All mandatory tests have been performed', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (7, 35, 11, true, true, true, 1, '2025-12-13 18:17:42.218999+02', 'All testing results are according to specification
All mandatory tests have been performed', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (8, 63, 11, true, true, false, NULL, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (11, 74, 20, true, true, true, 1, '2026-07-10 02:01:33.83174+03', 'All testing results are according to specification
------------
Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (9, 72, 18, true, true, true, 1, '2026-07-07 20:05:58.791421+03', 'All testing results are according to specification
------------
Veritatis itaque quis soluta labore tenetur', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (10, 73, 19, true, true, true, 1, '2026-07-07 20:07:20.403415+03', 'All testing results are according to specification
------------
Commodi ratione vero dicta maxime', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (12, 75, 21, true, true, true, 1, '2026-07-11 23:07:07.87595+03', 'All testing results are according to specification
------------
Veritatis itaque quis soluta labore tenetur', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (13, 76, 22, true, true, true, 1, '2026-07-17 22:01:52.032873+03', 'All testing results are according to specification
------------
Commodi ratione vero dicta maxime', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (14, 127, 23, true, true, true, 1, '2026-09-15 21:29:01.581003+03', 'Consequuntur iusto optio impedit iusto nihil quia', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (15, 102, 24, true, true, true, 1, '2026-09-16 22:47:00.687117+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (16, 143, 25, true, true, true, 1, '2026-09-17 15:44:37.189251+03', 'Sunt saepe veniam recusandae ex fuga id', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (17, 77, 29, true, true, true, 1, '2026-10-10 16:33:42.335992+03', 'Commodi ratione vero dicta maxime', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (18, 179, 25, true, true, true, 1, '2026-10-10 17:45:24.413744+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (19, 210, 32, true, true, true, 1, '2026-10-14 21:54:39.965176+03', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (20, 250, 30, true, true, true, 1, '2026-10-14 21:56:38.81796+03', 'Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (21, 251, 31, true, true, true, 1, '2026-10-14 21:58:05.520303+03', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (22, 452, 26, true, true, true, 1, '2026-12-18 17:58:39.890907+02', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.certificates OVERRIDING SYSTEM VALUE VALUES (23, 453, 33, true, true, true, 1, '2026-12-18 23:49:23.613743+02', 'Pellentesque malesuada nulla a mi. Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', NULL, false, NULL, NULL, NULL);


--
-- Data for Name: control_codes; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (1, 15, 'BATCH-REC-1-1', false, '2026-09-08 17:42:18.762014+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (2, 15, 'SN-REC-1-2', false, '2026-09-08 17:42:18.762861+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (3, 18, 'BATCH-REC-1-3', false, '2026-09-08 17:42:18.762865+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (4, 15, 'SN-REC-1-4', false, '2026-09-08 17:42:18.762866+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (5, 20, 'BATCH-REC-1-5', false, '2026-09-08 17:42:18.762868+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (6, 1, 'SN-REC-2-1', false, '2026-09-08 17:42:18.762869+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (7, 15, 'SN-REC-2-2', false, '2026-09-08 17:42:18.76287+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (8, 15, 'SN-REC-2-3', false, '2026-09-08 17:42:18.762871+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (9, 20, 'SN-REC-2-4', false, '2026-09-08 17:42:18.762873+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (10, 17, 'DEL-CODE-3-1', false, '2026-09-08 17:42:18.762874+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (11, 17, 'DEL-CODE-3-2', false, '2026-09-08 17:42:18.762875+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (12, 21, 'DEL-CODE-4-1', false, '2026-09-08 17:42:18.762876+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (13, 17, 'DEL-CODE-4-2', false, '2026-09-08 17:42:18.762877+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (14, 19, 'DEL-CODE-4-3', false, '2026-09-08 17:42:18.762881+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (15, 1, 'STORAGE-CODE-5-1', false, '2026-09-08 17:42:18.762882+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (16, 18, 'STORAGE-CODE-5-2', false, '2026-09-08 17:42:18.762884+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (17, 20, 'STORAGE-CODE-5-3', false, '2026-09-08 17:42:18.762885+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (18, 18, 'STORAGE-CODE-6-1', false, '2026-09-08 17:42:18.762887+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (19, 18, 'STORAGE-CODE-6-2', false, '2026-09-08 17:42:18.762888+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (20, 18, 'OWNERSHIP-CODE-7-1', false, '2026-09-08 17:42:18.762889+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (21, 8, 'OWNERSHIP-CODE-7-2', false, '2026-09-08 17:42:18.76289+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (22, 15, 'OWNERSHIP-CODE-7-3', false, '2026-09-08 17:42:18.762892+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (23, 18, 'OWNERSHIP-CODE-8-1', false, '2026-09-08 17:42:18.762893+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (24, 17, 'OWNERSHIP-CODE-8-2', false, '2026-09-08 17:42:18.762894+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (25, 17, 'OWNERSHIP-CODE-8-3', false, '2026-09-08 17:42:18.762896+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (26, 20, 'GEN-1-CODE-9-1', false, '2026-09-08 17:42:18.762897+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (27, 11, 'GEN-1-CODE-9-2', false, '2026-09-08 17:42:18.762899+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (28, 6, 'GEN-1-CODE-9-3', false, '2026-09-08 17:42:18.7629+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (29, 15, 'GEN-1-CODE-9-4', false, '2026-09-08 17:42:18.762901+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (30, 3, 'GEN-2-CODE-10-1', false, '2026-09-08 17:42:18.762902+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (31, 19, 'GEN-2-CODE-10-2', false, '2026-09-08 17:42:18.762904+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (32, 15, 'GEN-2-CODE-10-3', false, '2026-09-08 17:42:18.762905+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (33, 4, 'GEN-2-CODE-10-4', false, '2026-09-08 17:42:18.762906+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (34, 5, 'GEN-2-CODE-10-5', true, '2026-09-08 17:42:18.762908+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (35, 5, 'GEN-3-CODE-11-1', true, '2026-09-08 17:42:18.762909+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (36, 13, 'GEN-3-CODE-11-2', false, '2026-09-08 17:42:18.76291+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (37, 20, 'GEN-3-CODE-11-3', false, '2026-09-08 17:42:18.762911+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (38, 20, 'GEN-3-CODE-11-4', false, '2026-09-08 17:42:18.762913+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (39, 13, 'GEN-3-CODE-11-5', false, '2026-09-08 17:42:18.762914+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (40, 21, 'PROD-A-1-212858', false, '2026-09-08 17:42:18.762915+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (41, 1, 'GEN-1-2025-07-15', false, '2026-09-08 17:42:18.762916+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (42, 2, 'GEN-2-2025-07-15', false, '2026-09-08 17:42:18.762918+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (43, 3, 'GEN-3-2025-07-15', false, '2026-09-08 17:42:18.762919+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (44, 21, 'PROD-A-2-212858', false, '2026-09-08 17:42:18.76292+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (45, 1, 'GEN-1-2025-07-05', false, '2026-09-08 17:42:18.762921+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (46, 2, 'GEN-2-2025-07-05', false, '2026-09-08 17:42:18.762923+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (47, 21, 'PROD-A-3-212858', false, '2026-09-08 17:42:18.762924+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (48, 1, 'GEN-1-2025-06-25', false, '2026-09-08 17:42:18.762925+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (49, 2, 'GEN-2-2025-06-25', false, '2026-09-08 17:42:18.762927+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (50, 3, 'GEN-3-2025-06-25', false, '2026-09-08 17:42:18.762928+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (51, 21, 'PROD-A-4-212858', false, '2026-09-08 17:42:18.762929+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (52, 1, 'GEN-1-2025-06-15', false, '2026-09-08 17:42:18.76293+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (53, 2, 'GEN-2-2025-06-15', false, '2026-09-08 17:42:18.762932+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (54, 21, 'PROD-A-5-212858', false, '2026-09-08 17:42:18.762935+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (55, 1, 'GEN-1-2025-06-05', false, '2026-09-08 17:42:18.762937+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (56, 2, 'GEN-2-2025-06-05', false, '2026-09-08 17:42:18.762938+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (57, 3, 'GEN-3-2025-06-05', false, '2026-09-08 17:42:18.762939+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (58, 21, 'PROD-A-6-212858', false, '2026-09-08 17:42:18.76294+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (59, 1, 'GEN-1-2025-05-26', true, '2026-09-08 17:42:18.762941+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (60, 2, 'GEN-2-2025-05-26', true, '2026-09-08 17:42:18.762943+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (62, 4, 'GEN-4-2025-06-25', false, '2026-09-08 17:42:18.762944+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (63, 5, 'GEN-5-2025-06-25', true, '2026-09-08 17:42:18.762945+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (64, 3, 'GEN-3-2025-05-26', false, '2026-09-08 17:42:18.762947+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (65, 4, 'GEN-4-2025-05-26', false, '2026-09-08 17:42:18.762948+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (66, 3, 'GEN-3-2025-04-26', false, '2026-09-08 17:42:18.762949+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (67, 4, 'GEN-4-2025-04-26', false, '2026-09-08 17:42:18.76295+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (68, 5, 'GEN-5-2025-04-26', false, '2026-09-08 17:42:18.762951+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (69, 3, 'GEN-3-2025-03-27', true, '2026-09-08 17:42:18.762953+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (70, 4, 'GEN-4-2025-03-27', true, '2026-09-08 17:42:18.762954+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (71, 2, 'WERT-TER-ERT-ER', false, '2026-09-08 17:42:18.762955+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (72, 22, 'GEN-5-2026-07-06', true, '2026-09-08 17:42:18.762956+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (73, 23, 'GEN-5-2026-07-07', true, '2026-09-08 17:42:18.762957+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (74, 24, 'GEN-5-2026-07-08', true, '2026-09-08 17:42:18.762958+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (75, 25, 'LOT-04-BND-I95', true, '2026-09-08 17:42:18.76296+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (76, 26, 'LOT-04-BASE-01', true, '2026-09-08 17:42:18.762961+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (77, 27, 'CC-FAS01-001', true, '2026-09-08 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (78, 27, 'CC-FAS01-002', true, '2026-09-07 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (79, 27, 'CC-FAS01-003', true, '2026-09-06 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (80, 27, 'CC-FAS01-004', true, '2026-09-05 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (81, 27, 'CC-FAS01-005', true, '2026-09-04 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (82, 28, 'CC-PDC01-001', true, '2026-09-08 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (83, 28, 'CC-PDC01-002', true, '2026-09-07 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (84, 28, 'CC-PDC01-003', true, '2026-09-06 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (85, 28, 'CC-PDC01-004', true, '2026-09-05 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (86, 28, 'CC-PDC01-005', true, '2026-09-04 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (87, 29, 'CC-H2SO4-001', true, '2026-09-08 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (88, 29, 'CC-H2SO4-002', true, '2026-09-07 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (89, 29, 'CC-H2SO4-003', true, '2026-09-06 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (90, 29, 'CC-H2SO4-004', true, '2026-09-05 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (91, 29, 'CC-H2SO4-005', true, '2026-09-04 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (92, 30, 'CC-FER01-001', true, '2026-09-08 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (93, 30, 'CC-FER01-002', true, '2026-09-07 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (94, 30, 'CC-FER01-003', true, '2026-09-06 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (95, 30, 'CC-FER01-004', true, '2026-09-05 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (96, 30, 'CC-FER01-005', true, '2026-09-04 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (97, 31, 'CC-H2O01-001', true, '2026-09-08 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (98, 31, 'CC-H2O01-002', true, '2026-09-07 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (99, 31, 'CC-H2O01-003', true, '2026-09-06 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (100, 31, 'CC-H2O01-004', true, '2026-09-05 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (101, 31, 'CC-H2O01-005', true, '2026-09-04 12:41:39.363522+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (102, 32, 'RL-COD-COD01-001', true, '2026-09-09 16:35:09.356936+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (103, 32, 'RL-COD-COD01-002', true, '2026-09-09 16:35:09.36803+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (104, 32, 'RL-COD-COD01-003', true, '2026-09-09 16:35:09.368418+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (105, 32, 'RL-COD-COD01-004', true, '2026-09-09 16:35:09.3687+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (106, 32, 'RL-COD-COD01-005', true, '2026-09-09 16:35:09.368974+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (107, 33, 'RL-COD-COD02-001', true, '2026-09-09 16:35:09.369352+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (108, 33, 'RL-COD-COD02-002', true, '2026-09-09 16:35:09.369701+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (109, 33, 'RL-COD-COD02-003', true, '2026-09-09 16:35:09.369792+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (110, 33, 'RL-COD-COD02-004', true, '2026-09-09 16:35:09.369872+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (111, 33, 'RL-COD-COD02-005', true, '2026-09-09 16:35:09.369956+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (112, 34, 'RL-COD-COD04-001', true, '2026-09-09 16:35:09.37011+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (113, 34, 'RL-COD-COD04-002', true, '2026-09-09 16:35:09.370196+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (114, 34, 'RL-COD-COD04-003', true, '2026-09-09 16:35:09.370277+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (115, 34, 'RL-COD-COD04-004', true, '2026-09-09 16:35:09.371495+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (116, 34, 'RL-COD-COD04-005', true, '2026-09-09 16:35:09.3716+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (117, 35, 'RL-COD-COD05-001', true, '2026-09-09 16:35:09.371836+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (118, 35, 'RL-COD-COD05-002', true, '2026-09-09 16:35:09.371952+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (119, 35, 'RL-COD-COD05-003', true, '2026-09-09 16:35:09.372083+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (120, 35, 'RL-COD-COD05-004', true, '2026-09-09 16:35:09.372212+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (121, 35, 'RL-COD-COD05-005', true, '2026-09-09 16:35:09.372356+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (122, 36, 'RL-RAW-FAS-001', true, '2026-09-09 16:50:16.133322+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (123, 36, 'RL-RAW-FAS-002', true, '2026-09-09 16:50:16.149866+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (124, 36, 'RL-RAW-FAS-003', true, '2026-09-09 16:50:16.150412+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (125, 36, 'RL-RAW-FAS-004', true, '2026-09-09 16:50:16.150863+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (126, 36, 'RL-RAW-FAS-005', true, '2026-09-09 16:50:16.1513+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (127, 27, 'SOL-FAS-20260909-01', true, '2026-09-12 18:24:23.016849+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (128, 29, 'H2SO4-7741', true, '2026-09-15 20:29:23.901934+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (129, 29, 'H2SO4-7742', true, '2026-09-15 20:29:23.908804+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (130, 29, 'H2SO4-7743', true, '2026-09-15 20:29:23.909297+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (131, 29, 'H2SO4-7744', true, '2026-09-15 20:29:23.909697+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (132, 29, 'H2SO4-7745', true, '2026-09-15 20:29:23.910083+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (133, 38, 'HgSO4-3321', true, '2026-09-15 20:29:23.910545+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (134, 38, 'HgSO4-3322', true, '2026-09-15 20:29:23.911073+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (135, 38, 'HgSO4-3323', true, '2026-09-15 20:29:23.911291+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (136, 38, 'HgSO4-3324', true, '2026-09-15 20:29:23.9115+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (137, 38, 'HgSO4-3325', true, '2026-09-15 20:29:23.911709+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (138, 39, 'UPW-20260915-01', true, '2026-09-15 20:29:23.91206+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (139, 39, 'UPW-20260914-01', true, '2026-09-15 20:29:23.912379+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (140, 39, 'UPW-20260913-01', true, '2026-09-15 20:29:23.912585+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (141, 39, 'UPW-20260912-01', true, '2026-09-15 20:29:23.912784+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (142, 39, 'UPW-20260911-01', true, '2026-09-15 20:29:23.913002+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (143, 40, 'WW-EFF-2026-0907-01', true, '2026-09-17 15:36:20.873312+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (144, 41, 'HNO3-TMG-LOT-2026-01', true, '2026-10-09 10:42:31.519975+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (145, 41, 'HNO3-TMG-LOT-2026-02', true, '2026-10-08 10:42:31.536605+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (146, 41, 'HNO3-TMG-LOT-2026-03', true, '2026-10-07 10:42:31.537099+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (147, 41, 'HNO3-TMG-LOT-2026-04', true, '2026-10-06 10:42:31.537487+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (148, 41, 'HNO3-TMG-LOT-2026-05', true, '2026-10-05 10:42:31.537867+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (149, 42, 'HCL-TMG-LOT-2026-01', true, '2026-10-09 10:42:31.539157+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (150, 42, 'HCL-TMG-LOT-2026-02', true, '2026-10-08 10:42:31.539548+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (151, 42, 'HCL-TMG-LOT-2026-03', true, '2026-10-07 10:42:31.539739+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (152, 42, 'HCL-TMG-LOT-2026-04', true, '2026-10-06 10:42:31.539905+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (153, 42, 'HCL-TMG-LOT-2026-05', true, '2026-10-05 10:42:31.540016+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (154, 43, 'Y-IS-1000-LOT-2026-01', true, '2026-10-09 10:42:31.540125+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (155, 43, 'Y-IS-1000-LOT-2026-02', true, '2026-10-08 10:42:31.540231+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (156, 43, 'Y-IS-1000-LOT-2026-03', true, '2026-10-07 10:42:31.540337+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (157, 43, 'Y-IS-1000-LOT-2026-04', true, '2026-10-06 10:42:31.540447+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (158, 43, 'Y-IS-1000-LOT-2026-05', true, '2026-10-05 10:42:31.540556+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (159, 44, 'CD-STD-100-LOT-2026-01', true, '2026-10-09 10:42:31.540669+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (160, 44, 'CD-STD-100-LOT-2026-02', true, '2026-10-08 10:42:31.540775+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (161, 44, 'CD-STD-100-LOT-2026-03', true, '2026-10-07 10:42:31.540881+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (162, 44, 'CD-STD-100-LOT-2026-04', true, '2026-10-06 10:42:31.540991+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (163, 44, 'CD-STD-100-LOT-2026-05', true, '2026-10-05 10:42:31.541098+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (164, 45, 'CU-STD-100-LOT-2026-01', true, '2026-10-09 10:42:31.541206+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (165, 45, 'CU-STD-100-LOT-2026-02', true, '2026-10-08 10:42:31.541311+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (166, 45, 'CU-STD-100-LOT-2026-03', true, '2026-10-07 10:42:31.541418+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (167, 45, 'CU-STD-100-LOT-2026-04', true, '2026-10-06 10:42:31.541529+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (168, 45, 'CU-STD-100-LOT-2026-05', true, '2026-10-05 10:42:31.541637+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (169, 46, 'PB-STD-100-LOT-2026-01', true, '2026-10-09 10:42:31.541745+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (170, 46, 'PB-STD-100-LOT-2026-02', true, '2026-10-08 10:42:31.54186+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (171, 46, 'PB-STD-100-LOT-2026-03', true, '2026-10-07 10:42:31.54197+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (172, 46, 'PB-STD-100-LOT-2026-04', true, '2026-10-06 10:42:31.54208+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (173, 46, 'PB-STD-100-LOT-2026-05', true, '2026-10-05 10:42:31.542188+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (174, 47, 'ZN-STD-100-LOT-2026-01', true, '2026-10-09 10:42:31.542297+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (175, 47, 'ZN-STD-100-LOT-2026-02', true, '2026-10-08 10:42:31.542403+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (176, 47, 'ZN-STD-100-LOT-2026-03', true, '2026-10-07 10:42:31.542516+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (177, 47, 'ZN-STD-100-LOT-2026-04', true, '2026-10-06 10:42:31.542626+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (178, 47, 'ZN-STD-100-LOT-2026-05', true, '2026-10-05 10:42:31.542735+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (179, 40, 'WW-EFF-2026-0907-02', true, '2026-10-10 16:50:32.970229+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (180, 48, 'MSO4-SOL-LOT26-01', true, '2026-10-13 11:45:02.472248+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (181, 48, 'MSO4-SOL-LOT26-02', true, '2026-10-13 11:45:02.483524+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (182, 48, 'MSO4-SOL-LOT26-03', true, '2026-10-13 11:45:02.484399+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (183, 48, 'MSO4-SOL-LOT26-04', true, '2026-10-13 11:45:02.485143+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (184, 48, 'MSO4-SOL-LOT26-05', true, '2026-10-13 11:45:02.487599+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (185, 49, 'MSO4-PWD-LOT26-01', true, '2026-10-13 11:45:02.489274+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (186, 49, 'MSO4-PWD-LOT26-02', true, '2026-10-13 11:45:02.489849+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (187, 49, 'MSO4-PWD-LOT26-03', true, '2026-10-13 11:45:02.490505+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (188, 49, 'MSO4-PWD-LOT26-04', true, '2026-10-13 11:45:02.490767+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (189, 49, 'MSO4-PWD-LOT26-05', true, '2026-10-13 11:45:02.493035+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (190, 50, 'AAZ-SOL-LOT26-01', true, '2026-10-13 11:45:02.493631+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (191, 50, 'AAZ-SOL-LOT26-02', true, '2026-10-13 11:45:02.493907+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (192, 50, 'AAZ-SOL-LOT26-03', true, '2026-10-13 11:45:02.497291+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (193, 50, 'AAZ-SOL-LOT26-04', true, '2026-10-13 11:45:02.49755+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (194, 50, 'AAZ-SOL-LOT26-05', true, '2026-10-13 11:45:02.498451+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (195, 51, 'NAOH-PWD-LOT26-01', true, '2026-10-13 11:45:02.499038+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (196, 51, 'NAOH-PWD-LOT26-02', true, '2026-10-13 11:45:02.499279+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (197, 51, 'NAOH-PWD-LOT26-03', true, '2026-10-13 11:45:02.499499+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (198, 51, 'NAOH-PWD-LOT26-04', true, '2026-10-13 11:45:02.499719+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (199, 51, 'NAOH-PWD-LOT26-05', true, '2026-10-13 11:45:02.499941+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (200, 52, 'NAI-PWD-LOT26-01', true, '2026-10-13 11:45:02.514985+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (201, 52, 'NAI-PWD-LOT26-02', true, '2026-10-13 11:45:02.515578+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (202, 52, 'NAI-PWD-LOT26-03', true, '2026-10-13 11:45:02.522455+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (203, 52, 'NAI-PWD-LOT26-04', true, '2026-10-13 11:45:02.523853+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (204, 52, 'NAI-PWD-LOT26-05', true, '2026-10-13 11:45:02.524141+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (205, 53, 'NAN3-PWD-LOT26-01', true, '2026-10-13 11:45:02.525197+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (206, 53, 'NAN3-PWD-LOT26-02', true, '2026-10-13 11:45:02.525548+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (207, 53, 'NAN3-PWD-LOT26-03', true, '2026-10-13 11:45:02.526129+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (208, 53, 'NAN3-PWD-LOT26-04', true, '2026-10-13 11:45:02.526478+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (209, 53, 'NAN3-PWD-LOT26-05', true, '2026-10-13 11:45:02.526786+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (210, 54, 'STS-SOL-LOT26-01', true, '2026-10-13 11:45:02.529111+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (211, 54, 'STS-SOL-LOT26-02', true, '2026-10-13 11:45:02.529984+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (212, 54, 'STS-SOL-LOT26-03', true, '2026-10-13 11:45:02.530355+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (213, 54, 'STS-SOL-LOT26-04', true, '2026-10-13 11:45:02.530892+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (214, 54, 'STS-SOL-LOT26-05', true, '2026-10-13 11:45:02.531212+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (215, 55, 'STS-PWD-LOT26-01', true, '2026-10-13 11:45:02.531622+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (216, 55, 'STS-PWD-LOT26-02', true, '2026-10-13 11:45:02.531838+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (217, 55, 'STS-PWD-LOT26-03', true, '2026-10-13 11:45:02.53212+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (218, 55, 'STS-PWD-LOT26-04', true, '2026-10-13 11:45:02.532358+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (219, 55, 'STS-PWD-LOT26-05', true, '2026-10-13 11:45:02.532574+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (220, 56, 'STR-SOL-LOT26-01', true, '2026-10-13 11:45:02.533181+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (221, 56, 'STR-SOL-LOT26-02', true, '2026-10-13 11:45:02.533585+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (222, 56, 'STR-SOL-LOT26-03', true, '2026-10-13 11:45:02.533962+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (223, 56, 'STR-SOL-LOT26-04', true, '2026-10-13 11:45:02.535184+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (224, 56, 'STR-SOL-LOT26-05', true, '2026-10-13 11:45:02.536308+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (225, 57, 'STR-PWD-LOT26-01', true, '2026-10-13 11:45:02.537175+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (226, 57, 'STR-PWD-LOT26-02', true, '2026-10-13 11:45:02.537535+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (227, 57, 'STR-PWD-LOT26-03', true, '2026-10-13 11:45:02.539249+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (228, 57, 'STR-PWD-LOT26-04', true, '2026-10-13 11:45:02.53983+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (229, 57, 'STR-PWD-LOT26-05', true, '2026-10-13 11:45:02.540286+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (230, 58, 'KIO3-SOL-LOT26-01', true, '2026-10-13 11:45:02.540891+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (231, 58, 'KIO3-SOL-LOT26-02', true, '2026-10-13 11:45:02.54199+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (232, 58, 'KIO3-SOL-LOT26-03', true, '2026-10-13 11:45:02.542542+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (233, 58, 'KIO3-SOL-LOT26-04', true, '2026-10-13 11:45:02.542868+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (234, 58, 'KIO3-SOL-LOT26-05', true, '2026-10-13 11:45:02.543184+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (235, 59, 'KIO3-PWD-LOT26-01', true, '2026-10-13 11:45:02.54363+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (236, 59, 'KIO3-PWD-LOT26-02', true, '2026-10-13 11:45:02.543953+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (237, 59, 'KIO3-PWD-LOT26-03', true, '2026-10-13 11:45:02.546251+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (238, 59, 'KIO3-PWD-LOT26-04', true, '2026-10-13 11:45:02.547433+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (239, 59, 'KIO3-PWD-LOT26-05', true, '2026-10-13 11:45:02.547923+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (240, 60, 'KI-PWD-LOT26-01', true, '2026-10-13 11:45:02.54848+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (241, 60, 'KI-PWD-LOT26-02', true, '2026-10-13 11:45:02.548917+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (242, 60, 'KI-PWD-LOT26-03', true, '2026-10-13 11:45:02.549319+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (243, 60, 'KI-PWD-LOT26-04', true, '2026-10-13 11:45:02.549738+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (244, 60, 'KI-PWD-LOT26-05', true, '2026-10-13 11:45:02.550039+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (245, 48, 'MSO4-SOL-PROD26-01', true, '2026-10-13 12:21:45.764214+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (246, 48, 'MSO4-SOL-PROD26-02', true, '2026-10-13 12:21:45.778549+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (247, 48, 'MSO4-SOL-PROD26-03', true, '2026-10-13 12:21:45.779543+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (248, 48, 'MSO4-SOL-PROD26-04', true, '2026-10-13 12:21:45.780233+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (249, 48, 'MSO4-SOL-PROD26-05', true, '2026-10-13 12:21:45.780718+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (251, 62, 'WTR-SRV-2026-0812-04', true, '2026-10-14 21:47:37.172045+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (250, 61, 'RL-WDO-WDO01-001', true, '2026-10-14 19:17:06.244812+03');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (302, 73, 'LOT-KH2PO4-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (303, 73, 'LOT-KH2PO4-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (304, 73, 'LOT-KH2PO4-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (305, 73, 'LOT-KH2PO4-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (306, 73, 'LOT-KH2PO4-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (307, 74, 'LOT-ASCPWD-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (308, 74, 'LOT-ASCPWD-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (309, 74, 'LOT-ASCPWD-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (310, 74, 'LOT-ASCPWD-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (311, 74, 'LOT-ASCPWD-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (312, 75, 'LOT-AMMPWD-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (313, 75, 'LOT-AMMPWD-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (314, 75, 'LOT-AMMPWD-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (315, 75, 'LOT-AMMPWD-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (316, 75, 'LOT-AMMPWD-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (317, 76, 'LOT-SBKPWD-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (318, 76, 'LOT-SBKPWD-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (319, 76, 'LOT-SBKPWD-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (320, 76, 'LOT-SBKPWD-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (321, 76, 'LOT-SBKPWD-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (322, 77, 'LOT-K2SPWD-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (323, 77, 'LOT-K2SPWD-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (324, 77, 'LOT-K2SPWD-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (325, 77, 'LOT-K2SPWD-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (326, 77, 'LOT-K2SPWD-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (327, 78, 'LOT-PO4S50-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (328, 78, 'LOT-PO4S50-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (329, 78, 'LOT-PO4S50-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (330, 78, 'LOT-PO4S50-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (331, 78, 'LOT-PO4S50-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (332, 79, 'LOT-PO4S1-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (333, 79, 'LOT-PO4S1-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (334, 79, 'LOT-PO4S1-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (335, 79, 'LOT-PO4S1-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (336, 79, 'LOT-PO4S1-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (337, 80, 'LOT-ASCSOL-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (338, 80, 'LOT-ASCSOL-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (339, 80, 'LOT-ASCSOL-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (340, 80, 'LOT-ASCSOL-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (341, 80, 'LOT-ASCSOL-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (342, 81, 'LOT-AMMSOL-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (343, 81, 'LOT-AMMSOL-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (344, 81, 'LOT-AMMSOL-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (345, 81, 'LOT-AMMSOL-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (346, 81, 'LOT-AMMSOL-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (347, 82, 'LOT-K2SSOL-01', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (348, 82, 'LOT-K2SSOL-02', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (349, 82, 'LOT-K2SSOL-03', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (350, 82, 'LOT-K2SSOL-04', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (351, 82, 'LOT-K2SSOL-05', true, '2026-11-19 15:13:42.498632+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (352, 73, 'SUP-KH2PO4PWD-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (353, 73, 'SUP-KH2PO4PWD-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (354, 73, 'SUP-KH2PO4PWD-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (355, 73, 'SUP-KH2PO4PWD-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (356, 73, 'SUP-KH2PO4PWD-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (357, 74, 'SUP-ASCACDPWD-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (358, 74, 'SUP-ASCACDPWD-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (359, 74, 'SUP-ASCACDPWD-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (360, 74, 'SUP-ASCACDPWD-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (361, 74, 'SUP-ASCACDPWD-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (362, 75, 'SUP-AMMMOLPWD-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (363, 75, 'SUP-AMMMOLPWD-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (364, 75, 'SUP-AMMMOLPWD-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (365, 75, 'SUP-AMMMOLPWD-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (366, 75, 'SUP-AMMMOLPWD-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (367, 76, 'SUP-SBKTARPWD-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (368, 76, 'SUP-SBKTARPWD-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (369, 76, 'SUP-SBKTARPWD-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (370, 76, 'SUP-SBKTARPWD-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (371, 76, 'SUP-SBKTARPWD-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (372, 77, 'SUP-K2S2O8PWD-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (373, 77, 'SUP-K2S2O8PWD-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (374, 77, 'SUP-K2S2O8PWD-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (375, 77, 'SUP-K2S2O8PWD-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (376, 77, 'SUP-K2S2O8PWD-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (377, 78, 'SUP-PO4STD50-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (378, 78, 'SUP-PO4STD50-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (379, 78, 'SUP-PO4STD50-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (380, 78, 'SUP-PO4STD50-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (381, 78, 'SUP-PO4STD50-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (382, 79, 'SUP-PO4STD1-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (383, 79, 'SUP-PO4STD1-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (384, 79, 'SUP-PO4STD1-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (385, 79, 'SUP-PO4STD1-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (386, 79, 'SUP-PO4STD1-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (387, 80, 'SUP-ASCACDSOL-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (388, 80, 'SUP-ASCACDSOL-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (389, 80, 'SUP-ASCACDSOL-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (390, 80, 'SUP-ASCACDSOL-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (391, 80, 'SUP-ASCACDSOL-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (392, 81, 'SUP-ACDMOLSOL-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (393, 81, 'SUP-ACDMOLSOL-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (394, 81, 'SUP-ACDMOLSOL-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (395, 81, 'SUP-ACDMOLSOL-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (396, 81, 'SUP-ACDMOLSOL-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (397, 82, 'SUP-K2S2O8SOL-01', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (398, 82, 'SUP-K2S2O8SOL-02', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (399, 82, 'SUP-K2S2O8SOL-03', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (400, 82, 'SUP-K2S2O8SOL-04', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (401, 82, 'SUP-K2S2O8SOL-05', true, '2026-11-19 21:05:21.409926+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (452, 22, 'GEN-5-2026-07-07', true, '2026-12-18 17:55:27.929574+02');
INSERT INTO public.control_codes OVERRIDING SYSTEM VALUE VALUES (453, 26, 'LOT-04-BASE-02', true, '2026-12-18 23:22:15.571664+02');


--
-- Data for Name: electronic_signatures; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (14, 1, 'certificates', 17, 1, 'Approval', '2026-10-10 16:33:42.388534+03', 'f0129da5601082bce09152402b1aad4f9c21634d89aa862dfa1e547b44073905', 'Digitally Signed by: alice
Date/Time: 2026-10-10 13:33:42 UTC
Reason: Approval
Entity: certificates #17
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (17, 1, 'certificates', 18, 1, 'Approval', '2026-10-10 17:45:24.436453+03', 'b1b2eeeb86267a75551363425cdbfbc34b7fab19f56e101e8698131643c2236e', 'Digitally Signed by: alice
Date/Time: 2026-10-10 14:45:24 UTC
Reason: Approval
Entity: certificates #18
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (25, 1, 'certificates', 19, 1, 'Approval', '2026-10-14 21:54:40.018417+03', '6ed97d0a0ae5db8d17281da8577e3330ddcf9c935385a939fc1827f950eb21c2', 'Digitally Signed by: alice
Date/Time: 2026-10-14 18:54:40 UTC
Reason: Approval
Entity: certificates #19
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (27, 1, 'certificates', 20, 1, 'Approval', '2026-10-14 21:56:38.836129+03', '70028ab420f84f79707c2c46743ddd08ea25c8f852ebca96a69a8095f5f12f5b', 'Digitally Signed by: alice
Date/Time: 2026-10-14 18:56:38 UTC
Reason: Approval
Entity: certificates #20
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (29, 1, 'certificates', 21, 1, 'Approval', '2026-10-14 21:58:05.540767+03', 'bc114a2ce7fd4929e319eefc4ba11f5404224eb14d2b8e73c1e621a30fdf6bb2', 'Digitally Signed by: alice
Date/Time: 2026-10-14 18:58:05 UTC
Reason: Approval
Entity: certificates #21
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (31, 1, 'forms', 26, 1, 'Approval', '2026-12-18 17:52:12.962682+02', '3c64ca4ed6136ea0789089305b04a99af11327d0a383a20cd745bb74d57776a7', 'Digitally Signed by: alice
Date/Time: 2026-12-18 15:52:12 UTC
Reason: Approval
Entity: forms #26
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (32, 1, 'reports', 42, 1, 'Submission', '2026-12-18 17:58:39.671602+02', 'e9ee7c4fb451f3f1d486372338ca23bc6d5960774cdff8a87405f6b8b73a2c89', 'Digitally Signed by: alice
Date/Time: 2026-12-18 15:58:39 UTC
Reason: Submission
Entity: reports #42
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (33, 1, 'certificates', 22, 1, 'Approval', '2026-12-18 17:58:39.957137+02', '5bf5716459f9437196886ecb618552a601fbc13ee984c2ca0f0ea9f478cd9843', 'Digitally Signed by: alice
Date/Time: 2026-12-18 15:58:39 UTC
Reason: Approval
Entity: certificates #22
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (34, 1, 'forms', 27, 1, 'Approval', '2026-12-18 21:57:39.581142+02', '89bf122c14a906e376c2987130d6dfb40517f1df296d3cb501b62d8d75a37daa', 'Digitally Signed by: alice
Date/Time: 2026-12-18 19:57:39 UTC
Reason: Approval
Entity: forms #27
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (35, 1, 'specs', 22, 1, 'Cancellation', '2026-12-18 22:57:14.204302+02', '8d03a418e8c8e266611fa4a25be1ba55983ed19f39aedb2dd9f1f5b718c4e641', 'Digitally Signed by: alice
Date/Time: 2026-12-18 20:57:14 UTC
Reason: Cancellation
Entity: specs #22
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (36, 1, 'specs', 33, 1, 'Approval', '2026-12-18 22:57:14.216038+02', 'ca8074203d189ca4e3330ec571d0379de27c05f95400b6932a099511d7f999b9', 'Digitally Signed by: alice
Date/Time: 2026-12-18 20:57:14 UTC
Reason: Approval
Entity: specs #33
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (37, 1, 'reports', 43, 1, 'Submission', '2026-12-18 23:49:23.298621+02', '41fc680ec91f5ce8341a28330a911ed643a0efd81cf861a60b1fcbe07dd91feb', 'Digitally Signed by: alice
Date/Time: 2026-12-18 21:49:23 UTC
Reason: Submission
Entity: reports #43
Status: Verified (SHA-256 Digest Match)', '::1');
INSERT INTO public.electronic_signatures OVERRIDING SYSTEM VALUE VALUES (38, 1, 'certificates', 23, 1, 'Approval', '2026-12-18 23:49:23.702826+02', 'bbd390aa4121fdfd990757902beedddb78c56a1d4b457292b62bfebbac3a19f2', 'Digitally Signed by: alice
Date/Time: 2026-12-18 21:49:23 UTC
Reason: Approval
Entity: certificates #23
Status: Verified (SHA-256 Digest Match)', '::1');


--
-- Data for Name: equipment_calibration_statuses; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.equipment_calibration_statuses VALUES (1, 'Pass');
INSERT INTO public.equipment_calibration_statuses VALUES (2, 'Fail');
INSERT INTO public.equipment_calibration_statuses VALUES (3, 'Limited Use');
INSERT INTO public.equipment_calibration_statuses VALUES (4, 'Passed');


--
-- Data for Name: equipment_calibrations; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (1, 1, '2023-07-01', '2024-07-01', 'CERT-CM-2023-01', 'Instron Calibration Services', 1, 'Class Load Cell #LC-500 (Cert #CAL-8820)', 0.15, '2026-08-24 15:37:15.245797+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (2, 1, '2024-07-02', '2025-07-02', 'CERT-CM-2024-01', 'Instron Calibration Services', 1, 'Class Load Cell #LC-500 (Cert #CAL-9104)', 0.14, '2026-08-24 15:37:15.246661+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (3, 1, '2025-07-03', '2026-07-03', 'CERT-CM-2025-01', 'Instron Calibration Services', 1, 'Class Load Cell #LC-500 (Cert #CAL-9541)', 0.12, '2026-08-24 15:37:15.24668+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (4, 1, '2026-07-01', '2027-07-01', 'CERT-CM-2026-01', 'Instron Calibration Services', 1, 'Class Load Cell #LC-500 (Cert #CAL-9980)', 0.12, '2026-08-24 15:37:15.246689+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (5, 2, '2023-07-10', '2024-07-10', 'CERT-OV-2023-A', 'Thermal Tech Metrology', 1, 'Calibrated Thermocouple Array #TC-04 (Cert #T-1021)', 0.40, '2026-08-24 15:37:15.24722+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (6, 2, '2024-07-10', '2025-07-10', 'CERT-OV-2024-A', 'Thermal Tech Metrology', 1, 'Calibrated Thermocouple Array #TC-04 (Cert #T-1402)', 0.35, '2026-08-24 15:37:15.24723+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (7, 2, '2025-07-08', '2026-07-08', 'CERT-OV-2025-A', 'Thermal Tech Metrology', 1, 'Calibrated Thermocouple Array #TC-04 (Cert #T-1899)', 0.30, '2026-08-24 15:37:15.247237+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (8, 2, '2026-07-08', '2027-07-08', 'CERT-OV-2026-A', 'Thermal Tech Metrology', 1, 'Calibrated Thermocouple Array #TC-04 (Cert #T-2201)', 0.30, '2026-08-24 15:37:15.247242+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (9, 3, '2023-07-12', '2024-07-12', 'CERT-SHK-2023-01', 'Precision Mechanical Metrology', 1, 'Digital Tachometer & Timer Standard #ST-01', 0.05, '2026-08-24 15:37:15.247493+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (10, 3, '2024-07-12', '2025-07-12', 'CERT-SHK-2024-01', 'Precision Mechanical Metrology', 1, 'Digital Tachometer & Timer Standard #ST-01', 0.05, '2026-08-24 15:37:15.247503+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (11, 3, '2025-07-11', '2026-07-11', 'CERT-SHK-2025-01', 'Precision Mechanical Metrology', 1, 'Digital Tachometer & Timer Standard #ST-01', 0.04, '2026-08-24 15:37:15.24751+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (12, 3, '2026-07-10', '2027-07-10', 'CERT-SHK-2026-01', 'Precision Mechanical Metrology', 1, 'Digital Tachometer & Timer Standard #ST-01', 0.04, '2026-08-24 15:37:15.247516+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (13, 4, '2024-12-10', '2025-06-08', 'CERT-BAL1-2024-2', 'Accredited Weights & Measures', 1, 'Class E2 Mass Standard Set (Cert #W-8812)', 0.00015, '2026-08-24 15:37:15.24773+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (14, 4, '2025-06-08', '2025-12-05', 'CERT-BAL1-2025-1', 'Accredited Weights & Measures', 1, 'Class E2 Mass Standard Set (Cert #W-9102)', 0.00012, '2026-08-24 15:37:15.247738+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (15, 4, '2025-12-05', '2026-06-03', 'CERT-BAL1-2025-2', 'Accredited Weights & Measures', 1, 'Class E2 Mass Standard Set (Cert #W-9400)', 0.00010, '2026-08-24 15:37:15.247744+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (16, 4, '2026-06-02', '2026-11-29', 'CERT-BAL1-2026-1', 'Accredited Weights & Measures', 1, 'Class E2 Mass Standard Set (Cert #W-9811)', 0.00010, '2026-08-24 15:37:15.247752+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (17, 5, '2024-12-15', '2025-06-13', 'CERT-BAL2-2024-2', 'Accredited Weights & Measures', 1, 'Class F Heavy Mass Set (Cert #HW-2021)', 0.08, '2026-08-24 15:37:15.247941+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (18, 5, '2025-06-12', '2025-12-09', 'CERT-BAL2-2025-1', 'Accredited Weights & Measures', 1, 'Class F Heavy Mass Set (Cert #HW-2401)', 0.08, '2026-08-24 15:37:15.24795+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (19, 5, '2025-12-08', '2026-06-06', 'CERT-BAL2-2025-2', 'Accredited Weights & Measures', 1, 'Class F Heavy Mass Set (Cert #HW-2810)', 0.05, '2026-08-24 15:37:15.247957+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (20, 5, '2026-06-05', '2026-12-02', 'CERT-BAL2-2026-1', 'Accredited Weights & Measures', 1, 'Class F Heavy Mass Set (Cert #HW-3102)', 0.05, '2026-08-24 15:37:15.247963+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (21, 6, '2023-07-05', '2024-07-05', 'CERT-OV101-2023', 'Thermal Tech Metrology', 1, 'NIST Traceable Calibrated Thermocouple Array #TC-02 (Cert #T-8810)', 0.25, '2026-08-25 20:50:39.640105+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (22, 6, '2024-07-05', '2025-07-05', 'CERT-OV101-2024', 'Thermal Tech Metrology', 1, 'NIST Traceable Calibrated Thermocouple Array #TC-02 (Cert #T-9201)', 0.25, '2026-08-25 20:50:39.641318+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (23, 6, '2025-07-05', '2026-07-05', 'CERT-OV101-2025', 'Thermal Tech Metrology', 1, 'NIST Traceable Calibrated Thermocouple Array #TC-02 (Cert #T-9650)', 0.20, '2026-08-25 20:50:39.641334+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (24, 6, '2026-07-05', '2027-07-05', 'CERT-OV101-2026', 'Thermal Tech Metrology', 1, 'NIST Traceable Calibrated Thermocouple Array #TC-02 (Cert #T-10042)', 0.20, '2026-08-25 20:50:39.641342+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (124, 28, '2025-09-15', '2026-09-15', 'Internal QC-2025-01', 'Internal Quality Control', 1, 'Silica Gel Indicator Inspection', NULL, '2026-09-15 19:57:03.786404+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (125, 28, '2026-09-15', '2027-09-15', 'Internal QC-001', 'Internal Quality Control', 1, 'Silica Gel Indicator Inspection', NULL, '2026-09-15 19:57:03.786408+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (25, 7, '2023-07-01', '2024-07-01', 'CERT-CAL-2023-01', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1029)', 0.02, '2026-08-25 21:18:24.147114+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (26, 7, '2024-07-01', '2025-07-01', 'CERT-CAL-2024-01', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1410)', 0.02, '2026-08-25 21:18:24.147673+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (27, 7, '2025-07-01', '2026-07-01', 'CERT-CAL-2025-01', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1892)', 0.01, '2026-08-25 21:18:24.147684+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (28, 7, '2026-07-01', '2027-07-01', 'CERT-CAL-2026-01', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-2204)', 0.01, '2026-08-25 21:18:24.147693+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (29, 8, '2023-07-02', '2024-07-02', 'CERT-WB-2023-01', 'Thermal Tech Metrology', 1, 'NIST Traceable Temperature Standard Probe #PR-09', 0.10, '2026-08-25 21:18:24.148377+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (30, 8, '2024-07-02', '2025-07-02', 'CERT-WB-2024-01', 'Thermal Tech Metrology', 1, 'NIST Traceable Temperature Standard Probe #PR-09', 0.10, '2026-08-25 21:18:24.148395+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (31, 8, '2025-07-02', '2026-07-02', 'CERT-WB-2025-01', 'Thermal Tech Metrology', 1, 'NIST Traceable Temperature Standard Probe #PR-09', 0.08, '2026-08-25 21:18:24.148409+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (32, 8, '2026-07-02', '2027-07-02', 'CERT-WB-2026-01', 'Thermal Tech Metrology', 1, 'NIST Traceable Temperature Standard Probe #PR-09', 0.08, '2026-08-25 21:18:24.148421+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (33, 9, '2023-06-15', '2024-06-15', 'CERT-TH-2023-01', 'Primary Metrology Standards Lab', 1, 'Standard Platinum Resistance Thermometer (SPRT #112)', 0.02, '2026-08-25 21:18:24.148716+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (34, 9, '2024-06-15', '2025-06-15', 'CERT-TH-2024-01', 'Primary Metrology Standards Lab', 1, 'Standard Platinum Resistance Thermometer (SPRT #112)', 0.02, '2026-08-25 21:18:24.148727+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (35, 9, '2025-06-15', '2026-06-15', 'CERT-TH-2025-01', 'Primary Metrology Standards Lab', 1, 'Standard Platinum Resistance Thermometer (SPRT #112)', 0.01, '2026-08-25 21:18:24.148735+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (36, 9, '2026-06-15', '2027-06-15', 'CERT-TH-2026-01', 'Primary Metrology Standards Lab', 1, 'Standard Platinum Resistance Thermometer (SPRT #112)', 0.01, '2026-08-25 21:18:24.148742+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (37, 10, '2023-07-04', '2024-07-04', 'CERT-CAL2-2023', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1029)', 0.02, '2026-08-25 21:37:36.086478+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (38, 10, '2024-07-04', '2025-07-04', 'CERT-CAL2-2024', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1410)', 0.02, '2026-08-25 21:37:36.087247+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (39, 10, '2025-07-04', '2026-07-04', 'CERT-CAL2-2025', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-1892)', 0.01, '2026-08-25 21:37:36.08726+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (40, 10, '2026-07-04', '2027-07-04', 'CERT-CAL2-2026', 'Precision Metrology Inc.', 1, 'Metric Gauge Block Set Class 0 (Cert #GB-2204)', 0.01, '2026-08-25 21:37:36.08727+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (41, 11, '2023-07-01', '2024-07-01', 'CERT-CTK2-2023', 'Thermal Tech Metrology', 1, 'NIST Traceable Reference Thermometer Probe #PR-04', 0.15, '2026-08-25 21:37:36.088068+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (42, 11, '2024-07-01', '2025-07-01', 'CERT-CTK2-2024', 'Thermal Tech Metrology', 1, 'NIST Traceable Reference Thermometer Probe #PR-04', 0.15, '2026-08-25 21:37:36.088093+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (43, 11, '2025-07-01', '2026-07-01', 'CERT-CTK2-2025', 'Thermal Tech Metrology', 1, 'NIST Traceable Reference Thermometer Probe #PR-04', 0.10, '2026-08-25 21:37:36.088107+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (44, 11, '2026-07-01', '2027-07-01', 'CERT-CTK2-2026', 'Thermal Tech Metrology', 1, 'NIST Traceable Reference Thermometer Probe #PR-04', 0.10, '2026-08-25 21:37:36.08812+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (45, 12, '2023-06-28', '2024-06-28', 'CERT-FEEL-2023', 'Quality Assurance Calibration LLC', 1, 'Optical Flat & Master Micrometer Set (Cert #MM-8012)', 0.005, '2026-08-25 21:37:36.088529+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (46, 12, '2024-06-28', '2025-06-28', 'CERT-FEEL-2024', 'Quality Assurance Calibration LLC', 1, 'Optical Flat & Master Micrometer Set (Cert #MM-8410)', 0.005, '2026-08-25 21:37:36.088551+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (47, 12, '2025-06-28', '2026-06-28', 'CERT-FEEL-2025', 'Quality Assurance Calibration LLC', 1, 'Optical Flat & Master Micrometer Set (Cert #MM-8901)', 0.003, '2026-08-25 21:37:36.088564+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (48, 12, '2026-06-28', '2027-06-28', 'CERT-FEEL-2026', 'Quality Assurance Calibration LLC', 1, 'Optical Flat & Master Micrometer Set (Cert #MM-9204)', 0.003, '2026-08-25 21:37:36.088582+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (49, 13, '2023-07-10', '2024-07-10', 'CERT-SEV-2023', 'Optical Metrology Services', 1, 'NIST-Traceable Automated Optical Comparator (Cert #OPT-4011)', 0.005, '2026-08-25 21:57:42.807021+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (50, 13, '2024-07-10', '2025-07-10', 'CERT-SEV-2024', 'Optical Metrology Services', 1, 'NIST-Traceable Automated Optical Comparator (Cert #OPT-4450)', 0.005, '2026-08-25 21:57:42.807792+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (51, 13, '2025-07-10', '2026-07-10', 'CERT-SEV-2025', 'Optical Metrology Services', 1, 'NIST-Traceable Automated Optical Comparator (Cert #OPT-4902)', 0.003, '2026-08-25 21:57:42.809092+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (52, 13, '2026-07-10', '2027-07-10', 'CERT-SEV-2026', 'Optical Metrology Services', 1, 'NIST-Traceable Automated Optical Comparator (Cert #OPT-5310)', 0.003, '2026-08-25 21:57:42.809111+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (53, 14, '2023-07-05', '2024-07-05', 'CERT-SPL-2023', 'Quality Assurance Calibration LLC', 1, 'Digital Caliper Standard #CAL-02 (Cert #GB-1029)', 0.05, '2026-08-25 21:57:42.809849+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (54, 14, '2024-07-05', '2025-07-05', 'CERT-SPL-2024', 'Quality Assurance Calibration LLC', 1, 'Digital Caliper Standard #CAL-02 (Cert #GB-1410)', 0.05, '2026-08-25 21:57:42.809865+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (55, 14, '2025-07-05', '2026-07-05', 'CERT-SPL-2025', 'Quality Assurance Calibration LLC', 1, 'Digital Caliper Standard #CAL-02 (Cert #GB-1892)', 0.03, '2026-08-25 21:57:42.809875+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (56, 14, '2026-07-05', '2027-07-05', 'CERT-SPL-2026', 'Quality Assurance Calibration LLC', 1, 'Digital Caliper Standard #CAL-02 (Cert #GB-2204)', 0.03, '2026-08-25 21:57:42.809884+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (57, 15, '2023-06-20', '2024-06-20', 'CERT-TMR-2023', 'Primary Metrology Standards Lab', 1, 'Atomic Frequency Standard Master Clock #CLK-01', 0.001, '2026-08-25 21:57:42.810186+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (58, 15, '2024-06-20', '2025-06-20', 'CERT-TMR-2024', 'Primary Metrology Standards Lab', 1, 'Atomic Frequency Standard Master Clock #CLK-01', 0.001, '2026-08-25 21:57:42.810198+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (59, 15, '2025-06-20', '2026-06-20', 'CERT-TMR-2025', 'Primary Metrology Standards Lab', 1, 'Atomic Frequency Standard Master Clock #CLK-01', 0.001, '2026-08-25 21:57:42.810207+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (60, 15, '2026-06-20', '2027-06-20', 'CERT-TMR-2026', 'Primary Metrology Standards Lab', 1, 'Atomic Frequency Standard Master Clock #CLK-01', 0.001, '2026-08-25 21:57:42.810218+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (61, 16, '2022-01-27', '2023-01-27', 'CAL-EQ-COD-01-2022-001', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (62, 16, '2023-02-08', '2024-02-08', 'CAL-EQ-COD-01-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (63, 16, '2024-02-20', '2025-02-20', 'CAL-EQ-COD-01-2024-003', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (64, 16, '2025-03-04', '2026-03-04', 'CAL-EQ-COD-01-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (65, 16, '2026-03-16', '2027-03-16', 'CAL-EQ-COD-01-2026-005', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (66, 17, '2022-01-27', '2023-01-27', 'CAL-EQ-BUR-03-2022-001', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (67, 17, '2023-02-08', '2024-02-08', 'CAL-EQ-BUR-03-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (68, 17, '2024-02-20', '2025-02-20', 'CAL-EQ-BUR-03-2024-003', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (69, 17, '2025-03-04', '2026-03-04', 'CAL-EQ-BUR-03-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (70, 17, '2026-03-16', '2027-03-16', 'CAL-EQ-BUR-03-2026-005', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (71, 18, '2022-01-27', '2023-01-27', 'CAL-EQ-BAL-02-2022-001', 'Internal Metrology Department', 1, 'Troemner E1 Class Mass Set (SN-TRM-E1-0042)', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (72, 18, '2023-02-08', '2024-02-08', 'CAL-EQ-BAL-02-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Troemner E1 Class Mass Set (SN-TRM-E1-0042)', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (73, 18, '2024-02-20', '2025-02-20', 'CAL-EQ-BAL-02-2024-003', 'Internal Metrology Department', 1, 'Troemner E1 Class Mass Set (SN-TRM-E1-0042)', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (74, 18, '2025-03-04', '2026-03-04', 'CAL-EQ-BAL-02-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Troemner E1 Class Mass Set (SN-TRM-E1-0042)', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (75, 18, '2026-03-16', '2027-03-16', 'CAL-EQ-BAL-02-2026-005', 'Internal Metrology Department', 1, 'Troemner E1 Class Mass Set (SN-TRM-E1-0042)', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (76, 19, '2022-01-27', '2023-01-27', 'CAL-EQ-ENV-01-2022-001', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (77, 19, '2023-02-08', '2024-02-08', 'CAL-EQ-ENV-01-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (78, 19, '2024-02-20', '2025-02-20', 'CAL-EQ-ENV-01-2024-003', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (79, 19, '2025-03-04', '2026-03-04', 'CAL-EQ-ENV-01-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (80, 19, '2026-03-16', '2027-03-16', 'CAL-EQ-ENV-01-2026-005', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (81, 20, '2022-01-27', '2023-01-27', 'CAL-EQ-ENV-02-2022-001', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (82, 20, '2023-02-08', '2024-02-08', 'CAL-EQ-ENV-02-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (83, 20, '2024-02-20', '2025-02-20', 'CAL-EQ-ENV-02-2024-003', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (84, 20, '2025-03-04', '2026-03-04', 'CAL-EQ-ENV-02-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (85, 20, '2026-03-16', '2027-03-16', 'CAL-EQ-ENV-02-2026-005', 'Internal Metrology Department', 1, 'Fluke Pt100 Reference Sensor (SN-FLK-1523-88)', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (86, 21, '2022-01-27', '2023-01-27', 'CAL-EQ-THM-01-2022-001', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (87, 21, '2023-02-08', '2024-02-08', 'CAL-EQ-THM-01-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (88, 21, '2024-02-20', '2025-02-20', 'CAL-EQ-THM-01-2024-003', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (89, 21, '2025-03-04', '2026-03-04', 'CAL-EQ-THM-01-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (90, 21, '2026-03-16', '2027-03-16', 'CAL-EQ-THM-01-2026-005', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (91, 22, '2022-01-27', '2023-01-27', 'CAL-EQ-MASS-01-2022-001', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0015, '2022-01-27 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (92, 22, '2023-02-08', '2024-02-08', 'CAL-EQ-MASS-01-2023-002', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0020, '2023-02-08 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (93, 22, '2024-02-20', '2025-02-20', 'CAL-EQ-MASS-01-2024-003', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0025, '2024-02-20 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (94, 22, '2025-03-04', '2026-03-04', 'CAL-EQ-MASS-01-2025-004', 'ISO/IEC 17025 Accredited Calib Lab Ltd', 1, 'NIST Traceable Reference Standards Set #4', 0.0030, '2025-03-04 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (95, 22, '2026-03-16', '2027-03-16', 'CAL-EQ-MASS-01-2026-005', 'Internal Metrology Department', 1, 'NIST Traceable Reference Standards Set #4', 0.0035, '2026-03-16 00:00:00+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (96, 23, '2021-11-15', '2022-11-15', 'CERT-2021-00891', 'Metrology Tech Services', 1, 'Fluke 1524 Reference Thermometer (SN: 349102)', 0.15, '2026-09-12 15:32:30.758015+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (97, 23, '2022-11-10', '2023-11-10', 'CERT-2022-01102', 'Metrology Tech Services', 1, 'Fluke 1524 Reference Thermometer (SN: 349102)', 0.12, '2026-09-12 15:32:30.766459+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (98, 23, '2023-11-12', '2024-11-12', 'CERT-2023-01450', 'Apex Calibration Labs', 1, 'Fluke 1524 Reference Thermometer (SN: 481029)', 0.14, '2026-09-12 15:32:30.766625+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (99, 23, '2024-11-14', '2025-11-14', 'CERT-2024-01892', 'Apex Calibration Labs', 1, 'Fluke 1524 Reference Thermometer (SN: 481029)', 0.10, '2026-09-12 15:32:30.766629+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (100, 23, '2025-11-15', '2026-11-15', 'CERT-2025-02301', 'Apex Calibration Labs', 1, 'Fluke 1524 Reference Thermometer (SN: 481029)', 0.11, '2026-09-12 15:32:30.766633+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (101, 24, '2022-01-15', '2023-01-15', 'CC-2022-0112', 'Metrology Services Inc.', 1, 'E2 Class Mass Set (Std-001)', 0.0001, '2026-09-15 19:57:03.775333+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (102, 24, '2023-01-15', '2024-01-15', 'CC-2023-0145', 'Metrology Services Inc.', 1, 'E2 Class Mass Set (Std-001)', 0.0001, '2026-09-15 19:57:03.784459+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (103, 24, '2024-01-15', '2025-01-15', 'CC-2024-0162', 'Metrology Services Inc.', 1, 'E2 Class Mass Set (Std-001)', 0.0001, '2026-09-15 19:57:03.784471+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (104, 24, '2025-01-15', '2026-01-15', 'CC-2025-0178', 'Metrology Services Inc.', 1, 'E2 Class Mass Set (Std-001)', 0.0001, '2026-09-15 19:57:03.784476+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (105, 24, '2026-01-15', '2027-01-15', 'CC-2026-0189', 'Metrology Services Inc.', 1, 'E2 Class Mass Set (Std-001)', 0.0001, '2026-09-15 19:57:03.78448+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (106, 25, '2022-06-30', '2023-06-30', 'CC-2022-0010', 'Volumetric Calib Lab', 1, 'ISO 4787 Gravimetric Water Std', 0.40, '2026-09-15 19:57:03.785662+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (107, 25, '2023-06-30', '2024-06-30', 'CC-2023-0021', 'Volumetric Calib Lab', 1, 'ISO 4787 Gravimetric Water Std', 0.40, '2026-09-15 19:57:03.78568+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (108, 25, '2024-06-30', '2025-06-30', 'CC-2024-0033', 'Volumetric Calib Lab', 1, 'ISO 4787 Gravimetric Water Std', 0.40, '2026-09-15 19:57:03.785684+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (109, 25, '2025-06-30', '2026-06-30', 'CC-2025-0039', 'Volumetric Calib Lab', 1, 'ISO 4787 Gravimetric Water Std', 0.40, '2026-09-15 19:57:03.78569+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (110, 25, '2026-06-30', '2027-06-30', 'CC-2026-0044', 'Volumetric Calib Lab', 1, 'ISO 4787 Gravimetric Water Std', 0.40, '2026-09-15 19:57:03.785693+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (111, 26, '2021-11-20', '2022-11-20', 'CC-2021-0301', 'Metrohm Field Service', 1, 'Gravimetric/Potentiometric Std', 0.001, '2026-09-15 19:57:03.785923+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (112, 26, '2022-11-20', '2023-11-20', 'CC-2022-0335', 'Metrohm Field Service', 1, 'Gravimetric/Potentiometric Std', 0.001, '2026-09-15 19:57:03.785931+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (113, 26, '2023-11-20', '2024-11-20', 'CC-2023-0370', 'Metrohm Field Service', 1, 'Gravimetric/Potentiometric Std', 0.001, '2026-09-15 19:57:03.785935+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (114, 26, '2024-11-20', '2025-11-20', 'CC-2024-0398', 'Metrohm Field Service', 1, 'Gravimetric/Potentiometric Std', 0.001, '2026-09-15 19:57:03.785938+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (115, 26, '2025-11-20', '2026-11-20', 'CC-2026-0412', 'Metrohm Field Service', 1, 'Gravimetric/Potentiometric Std', 0.001, '2026-09-15 19:57:03.785941+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (116, 27, '2022-02-28', '2023-02-28', 'CC-2022-0210', 'Precision Calib Services', 1, 'ISO 8655 Gravimetric Method', 0.020, '2026-09-15 19:57:03.786182+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (117, 27, '2023-02-28', '2024-02-28', 'CC-2023-0245', 'Precision Calib Services', 1, 'ISO 8655 Gravimetric Method', 0.020, '2026-09-15 19:57:03.786191+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (118, 27, '2024-02-28', '2025-02-28', 'CC-2024-0272', 'Precision Calib Services', 1, 'ISO 8655 Gravimetric Method', 0.020, '2026-09-15 19:57:03.786195+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (119, 27, '2025-02-28', '2026-02-28', 'CC-2025-0289', 'Precision Calib Services', 1, 'ISO 8655 Gravimetric Method', 0.020, '2026-09-15 19:57:03.786199+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (120, 27, '2026-02-28', '2027-02-28', 'CC-2026-0301', 'Precision Calib Services', 1, 'ISO 8655 Gravimetric Method', 0.020, '2026-09-15 19:57:03.786202+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (121, 28, '2022-09-15', '2023-09-15', 'Internal QC-2022-01', 'Internal Quality Control', 1, 'Silica Gel Indicator Inspection', NULL, '2026-09-15 19:57:03.78639+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (122, 28, '2023-09-15', '2024-09-15', 'Internal QC-2023-01', 'Internal Quality Control', 1, 'Silica Gel Indicator Inspection', NULL, '2026-09-15 19:57:03.786397+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (123, 28, '2024-09-15', '2025-09-15', 'Internal QC-2024-01', 'Internal Quality Control', 1, 'Silica Gel Indicator Inspection', NULL, '2026-09-15 19:57:03.786401+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (126, 29, '2023-04-09', '2024-04-08', 'CAL-DIG-2022-01', 'Metrology Tech A', 1, 'NIST Traceable Temp Probe SN-901', 0.15, '2023-04-09 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (127, 29, '2024-04-08', '2025-04-08', 'CAL-DIG-2023-01', 'Metrology Tech A', 1, 'NIST Traceable Temp Probe SN-901', 0.15, '2024-04-08 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (128, 29, '2025-04-08', '2026-04-08', 'CAL-DIG-2024-01', 'Metrology Tech B', 1, 'NIST Traceable Temp Probe SN-901', 0.12, '2025-04-08 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (129, 29, '2026-04-08', '2027-04-08', 'CAL-DIG-2025-01', 'Metrology Tech B', 1, 'NIST Traceable Temp Probe SN-904', 0.10, '2026-04-08 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (130, 29, '2026-09-30', '2027-09-30', 'CAL-DIG-2026-01', 'Metrology Tech C', 1, 'NIST Traceable Temp Probe SN-904', 0.10, '2026-09-30 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (131, 30, '2023-06-08', '2024-06-07', 'CAL-PART-2022-01', 'Cleanroom Calibrations Inc.', 1, 'PSL Spheres Standard Set ISO 21501-4', 0.05, '2023-06-08 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (132, 30, '2024-06-07', '2025-06-07', 'CAL-PART-2023-01', 'Cleanroom Calibrations Inc.', 1, 'PSL Spheres Standard Set ISO 21501-4', 0.05, '2024-06-07 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (133, 30, '2025-06-07', '2026-06-07', 'CAL-PART-2024-01', 'Cleanroom Calibrations Inc.', 1, 'PSL Spheres Standard Set ISO 21501-4', 0.04, '2025-06-07 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (134, 30, '2026-02-07', '2027-02-07', 'CAL-PART-2025-01', 'Cleanroom Calibrations Inc.', 1, 'PSL Spheres Standard Set ISO 21501-4', 0.04, '2026-02-07 10:43:37.00316+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (135, 30, '2026-09-25', '2027-09-25', 'CAL-PART-2026-01', 'Cleanroom Calibrations Inc.', 1, 'PSL Spheres Standard Set ISO 21501-4', 0.03, '2026-09-25 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (136, 31, '2024-10-20', '2025-04-18', 'CAL-WTR-2024-01', 'Water Quality Metrology', 1, 'ASTM D1125 Reference Resistivity Cell', 0.02, '2024-10-20 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (137, 31, '2025-04-18', '2025-10-15', 'CAL-WTR-2024-02', 'Water Quality Metrology', 1, 'ASTM D1125 Reference Resistivity Cell', 0.02, '2025-04-18 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (138, 31, '2025-10-15', '2026-04-13', 'CAL-WTR-2025-01', 'Water Quality Metrology', 1, 'ASTM D1125 Reference Resistivity Cell', 0.01, '2025-10-15 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (139, 31, '2026-04-13', '2026-10-10', 'CAL-WTR-2025-02', 'Water Quality Metrology', 1, 'ASTM D1125 Reference Resistivity Cell', 0.01, '2026-04-13 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (140, 31, '2026-10-05', '2027-04-03', 'CAL-WTR-2026-01', 'Water Quality Metrology', 1, 'ASTM D1125 Reference Resistivity Cell', 0.01, '2026-10-05 10:43:37.00316+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (141, 32, '2021-10-14', '2022-10-14', 'BUR-03-CERT-2022', 'Metrology Lab Technician 1', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.001, '2026-10-13 11:25:24.964705+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (142, 32, '2022-10-14', '2023-10-14', 'BUR-03-CERT-2023', 'Metrology Lab Technician 2', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.002, '2026-10-13 11:25:24.972691+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (143, 32, '2023-10-14', '2024-10-13', 'BUR-03-CERT-2024', 'Metrology Lab Technician 3', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.003, '2026-10-13 11:25:24.972916+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (144, 32, '2024-10-13', '2025-10-13', 'BUR-03-CERT-2025', 'Metrology Lab Technician 4', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.004, '2026-10-13 11:25:24.973121+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (145, 32, '2025-10-13', '2026-10-13', 'BUR-03-CERT-2026', 'Metrology Lab Technician 5', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.005, '2026-10-13 11:25:24.973315+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (146, 33, '2021-10-14', '2022-10-14', 'BOD-300-01-CERT-2022', 'Metrology Lab Technician 1', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.001, '2026-10-13 11:25:24.973702+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (147, 33, '2022-10-14', '2023-10-14', 'BOD-300-01-CERT-2023', 'Metrology Lab Technician 2', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.002, '2026-10-13 11:25:24.974083+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (148, 33, '2023-10-14', '2024-10-13', 'BOD-300-01-CERT-2024', 'Metrology Lab Technician 3', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.003, '2026-10-13 11:25:24.974141+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (149, 33, '2024-10-13', '2025-10-13', 'BOD-300-01-CERT-2025', 'Metrology Lab Technician 4', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.004, '2026-10-13 11:25:24.974192+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (150, 33, '2025-10-13', '2026-10-13', 'BOD-300-01-CERT-2026', 'Metrology Lab Technician 5', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.005, '2026-10-13 11:25:24.974243+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (151, 34, '2021-10-14', '2022-10-14', 'BUR-04-CERT-2022', 'Metrology Lab Technician 1', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.001, '2026-10-13 11:25:24.974794+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (152, 34, '2022-10-14', '2023-10-14', 'BUR-04-CERT-2023', 'Metrology Lab Technician 2', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.002, '2026-10-13 11:25:24.974879+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (153, 34, '2023-10-14', '2024-10-13', 'BUR-04-CERT-2024', 'Metrology Lab Technician 3', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.003, '2026-10-13 11:25:24.974934+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (154, 34, '2024-10-13', '2025-10-13', 'BUR-04-CERT-2025', 'Metrology Lab Technician 4', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.004, '2026-10-13 11:25:24.974985+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (155, 34, '2025-10-13', '2026-10-13', 'BUR-04-CERT-2026', 'Metrology Lab Technician 5', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.005, '2026-10-13 11:25:24.975034+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (156, 35, '2021-10-14', '2022-10-14', 'EF-250-01-CERT-2022', 'Metrology Lab Technician 1', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.001, '2026-10-13 11:25:24.975338+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (157, 35, '2022-10-14', '2023-10-14', 'EF-250-01-CERT-2023', 'Metrology Lab Technician 2', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.002, '2026-10-13 11:25:24.975416+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (158, 35, '2023-10-14', '2024-10-13', 'EF-250-01-CERT-2024', 'Metrology Lab Technician 3', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.003, '2026-10-13 11:25:24.975467+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (159, 35, '2024-10-13', '2025-10-13', 'EF-250-01-CERT-2025', 'Metrology Lab Technician 4', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.004, '2026-10-13 11:25:24.975516+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (160, 35, '2025-10-13', '2026-10-13', 'EF-250-01-CERT-2026', 'Metrology Lab Technician 5', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.005, '2026-10-13 11:25:24.975568+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (161, 36, '2021-10-14', '2022-10-14', 'MS-01-CERT-2022', 'Metrology Lab Technician 1', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.001, '2026-10-13 11:25:24.97576+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (162, 36, '2022-10-14', '2023-10-14', 'MS-01-CERT-2023', 'Metrology Lab Technician 2', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.002, '2026-10-13 11:25:24.975814+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (163, 36, '2023-10-14', '2024-10-13', 'MS-01-CERT-2024', 'Metrology Lab Technician 3', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.003, '2026-10-13 11:25:24.975892+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (164, 36, '2024-10-13', '2025-10-13', 'MS-01-CERT-2025', 'Metrology Lab Technician 4', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.004, '2026-10-13 11:25:24.975965+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (165, 36, '2025-10-13', '2026-10-13', 'MS-01-CERT-2026', 'Metrology Lab Technician 5', 4, 'Primary Certified Reference Standard Set ISO-17025', 0.005, '2026-10-13 11:25:24.976021+03');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (166, 40, '2024-05-01', '2025-05-01', 'CAL-2024-ACL-003', 'Thermal Validation & Metrology Ltd.', 1, 'Traceable Pt100 Sensors & Digital Pressure Reference Gauge', 0.4500, '2026-11-19 14:50:08.217953+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (167, 41, '2026-10-20', '2027-04-20', 'CAL-2026-PHM-005', 'Electrochemistry Metrology Group', 1, 'NIST-Traceable Buffers pH 4.01, 7.00, 10.01 & Slope/Offset Check', 0.0150, '2026-11-19 14:50:08.238352+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (168, 38, '2023-06-15', '2024-06-15', 'CAL-2023-CUV-002', 'Optical Metrology Services', 1, 'Certified Digital Caliper & Matched Cuvette Pair Transmission Check', 0.0100, '2026-11-19 14:50:08.238363+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (169, 38, '2022-06-15', '2023-06-15', 'CAL-2022-CUV-001', 'Optical Metrology Services', 1, 'Certified Digital Caliper & Reference Water Absorbance at 880 nm', 0.0100, '2026-11-19 14:50:08.238367+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (170, 40, '2023-05-01', '2024-05-01', 'CAL-2023-ACL-002', 'Thermal Validation & Metrology Ltd.', 1, 'Traceable Pt100 Temperature Sensors (121.0°C ± 0.5°C Mapping)', 0.4500, '2026-11-19 14:50:08.238371+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (171, 37, '2026-06-15', '2027-06-15', 'CAL-2026-SPEC-005', 'Accredited Metrology Lab ISO 17025', 1, 'NIST SRM 930e Filters & Certified Phosphate Absorbance Check', 0.0030, '2026-11-19 14:50:08.238395+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (172, 42, '2022-08-01', '2023-08-01', 'CAL-2022-ICP-001', 'Spectroscopy Field Metrology', 1, 'NIST-Traceable Multi-Element Calibration Standards (Cd, P, Y)', 1.5000, '2026-11-19 14:50:08.238398+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (173, 39, '2026-03-10', '2026-09-10', 'CAL-2026-PIP-004', 'Internal Pipette Calibration Lab', 1, 'ISO 8655 Gravimetric Balance Method (0.5 mL, 2.5 mL, 5.0 mL)', 0.0050, '2026-11-19 14:50:08.238402+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (174, 41, '2025-04-20', '2025-10-20', 'CAL-2025-PHM-002', 'Electrochemistry Metrology Group', 1, 'NIST-Traceable Buffers pH 4.01, 7.00, 10.01 & Reference Thermometer', 0.0200, '2026-11-19 14:50:08.238406+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (175, 41, '2025-10-20', '2026-04-20', 'CAL-2025-PHM-003', 'Electrochemistry Metrology Group', 1, 'Certified pH Buffers (4.00, 7.00, 9.21) & mV Simulator', 0.0150, '2026-11-19 14:50:08.238409+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (176, 37, '2024-06-15', '2025-06-15', 'CAL-2024-SPEC-003', 'Accredited Metrology Lab ISO 17025', 1, 'NIST SRM 930e Filters & 880 nm Photometric Linearity Standard', 0.0035, '2026-11-19 14:50:08.238412+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (177, 40, '2022-05-01', '2023-05-01', 'CAL-2022-ACL-001', 'Thermal Validation & Metrology Ltd.', 1, 'Multi-Channel Traceable Pt100 Data Loggers & Reference Pressure Gauge', 0.5000, '2026-11-19 14:50:08.238436+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (178, 39, '2025-03-10', '2025-09-10', 'CAL-2025-PIP-002', 'Internal Pipette Calibration Lab', 1, 'ISO 8655 Gravimetric Balance Method (10%, 50%, 100% Volume Points)', 0.0055, '2026-11-19 14:50:08.238439+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (179, 37, '2025-06-15', '2026-06-15', 'CAL-2025-SPEC-004', 'Accredited Metrology Lab ISO 17025', 1, 'NIST SRM 930e Filters, Holmium Oxide & Stray Light Standard', 0.0032, '2026-11-19 14:50:08.238442+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (180, 39, '2026-09-10', '2027-03-10', 'CAL-2026-PIP-005', 'Internal Pipette Calibration Lab', 1, 'ISO 8655 Gravimetric Verification with Traceable Temp/Density Correction', 0.0050, '2026-11-19 14:50:08.238444+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (181, 42, '2025-08-01', '2026-08-01', 'CAL-2025-ICP-004', 'Spectroscopy Field Metrology', 1, 'NIST-Traceable Calibration Check Standards & Nebulizer Flow Check', 1.1000, '2026-11-19 14:50:08.238447+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (182, 37, '2023-06-15', '2024-06-15', 'CAL-2023-SPEC-002', 'Accredited Metrology Lab ISO 17025', 1, 'NIST SRM 930e Filters & Certified Absorbance Reference Set', 0.0038, '2026-11-19 14:50:08.23845+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (183, 39, '2025-09-10', '2026-03-10', 'CAL-2025-PIP-003', 'Internal Pipette Calibration Lab', 1, 'ISO 8655 Gravimetric Balance Method & Traceable Thermometer', 0.0055, '2026-11-19 14:50:08.238453+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (184, 40, '2026-05-01', '2027-05-01', 'CAL-2026-ACL-005', 'Thermal Validation & Metrology Ltd.', 1, 'Traceable Pt100 Thermal Uniformity & Pressure Gauge Calibration', 0.4000, '2026-11-19 14:50:08.238477+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (185, 38, '2024-06-15', '2025-06-15', 'CAL-2024-CUV-003', 'Optical Metrology Services', 1, 'Certified Caliper & Blank Absorbance Difference Check (< 0.002 Abs)', 0.0080, '2026-11-19 14:50:08.23848+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (186, 41, '2024-10-20', '2025-04-20', 'CAL-2024-PHM-001', 'Electrochemistry Metrology Group', 1, 'NIST-Traceable Buffer Solutions pH 4.01, 7.00, 10.01 & ATC Probe', 0.0200, '2026-11-19 14:50:08.238483+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (187, 42, '2026-08-01', '2027-08-01', 'CAL-2026-ICP-005', 'Spectroscopy Field Metrology', 1, 'NIST-Traceable Multi-Element CRM & Optical Emission Linearity', 1.0000, '2026-11-19 14:50:08.238487+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (188, 38, '2026-06-15', '2027-06-15', 'CAL-2026-CUV-005', 'Optical Metrology Services', 1, 'Certified Caliper & 880 nm Cuvette Pair Matching Verification', 0.0075, '2026-11-19 14:50:08.23849+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (189, 38, '2025-06-15', '2026-06-15', 'CAL-2025-CUV-004', 'Optical Metrology Services', 1, 'Certified Caliper & UV-Vis Pathlength Verification Standard', 0.0080, '2026-11-19 14:50:08.238492+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (190, 39, '2024-09-10', '2025-03-10', 'CAL-2024-PIP-001', 'Internal Pipette Calibration Lab', 1, 'E1 Mass Set + Analytical Balance + Distilled Water Gravimetric Method (ISO 8655)', 0.0060, '2026-11-19 14:50:08.238495+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (191, 42, '2023-08-01', '2024-08-01', 'CAL-2023-ICP-002', 'Spectroscopy Field Metrology', 1, 'NIST SRM Multi-Element Solution & Wavelength Alignment Check', 1.2500, '2026-11-19 14:50:08.238822+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (192, 37, '2022-06-15', '2023-06-15', 'CAL-2022-SPEC-001', 'Accredited Metrology Lab ISO 17025', 1, 'NIST SRM 930e Neutral Density Filters & Holmium Oxide Wavelength Filter', 0.0040, '2026-11-19 14:50:08.238825+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (193, 42, '2024-08-01', '2025-08-01', 'CAL-2024-ICP-003', 'Spectroscopy Field Metrology', 1, 'NIST-Traceable Cd/P Standards & RF Power / Gas Flow Verification', 1.2500, '2026-11-19 14:50:08.23885+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (194, 41, '2026-04-20', '2026-10-20', 'CAL-2026-PHM-004', 'Electrochemistry Metrology Group', 1, 'Certified pH Buffers (4.01, 7.00, 10.01) & ATC Pt100 Sensor', 0.0150, '2026-11-19 14:50:08.238853+02');
INSERT INTO public.equipment_calibrations OVERRIDING SYSTEM VALUE VALUES (195, 40, '2025-05-01', '2026-05-01', 'CAL-2025-ACL-004', 'Thermal Validation & Metrology Ltd.', 1, 'Traceable Pt100 Chamber Mapping & Timer Verification', 0.4000, '2026-11-19 14:50:08.238856+02');


--
-- Data for Name: equipment_statuses; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.equipment_statuses VALUES (1, 'Active');
INSERT INTO public.equipment_statuses VALUES (2, 'Inactive');
INSERT INTO public.equipment_statuses VALUES (3, 'Calibration Due');
INSERT INTO public.equipment_statuses VALUES (4, 'Out of Service');


--
-- Data for Name: equipments; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (24, 'BAL-003', 'Analytical Balance  (5-Dec)', 'Mettler Toledo', 'XPE205', 'MT-XPE205-8841', 'Lab Control Zone 3', 1, 365, '2027-01-15', '2026-09-15 19:57:03.77107+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (18, 'BAL-004', 'Analytical Balance (0.1 mg)', 'Mettler Toledo', 'MS204TS', 'SN-MS204-7731', 'Weighing Room 102', 1, 365, '2027-01-20', '2026-09-09 11:57:15.378238+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (28, 'DES-001', 'Desiccator Vessel', 'Schott Duran', 'Glass (Silica)', 'DES-001-SN', 'Lab Control Zone 3', 1, 365, '2027-09-15', '2026-09-15 19:57:03.774715+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (27, 'PIP-010', 'Volumetric Pipette (10 mL)', 'Eppendorf', 'Reference 2 Class A', 'PIP-010-SN', 'Lab Control Zone 3', 1, 365, '2027-02-28', '2026-09-15 19:57:03.774642+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (26, 'TIT-007', 'Digital Piston Titrator', 'Metrohm', 'Eco Titrator 20 mL', 'TIT-007-SN', 'Lab Control Zone 3', 1, 365, '2026-11-20', '2026-09-15 19:57:03.774554+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (25, 'VF-1000-02', 'Volumetric Flask (1000 mL)', 'Brand E-MIL', 'Class A', 'VF-1000-02-SN', 'Lab Control Zone 3', 1, 365, '2027-06-30', '2026-09-15 19:57:03.774434+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (23, 'OV-103', 'Drying Oven: Memmert UN55 Universal Oven', 'Memmert', 'UN55', 'SN-MEM-2021-5501', 'Analytical Prep Lab - Room 204', 1, 365, '2026-11-15', '2026-09-12 15:32:30.753728+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (22, 'EQ-MASS-01', 'E1 Class Stainless Steel Calibration Weights', 'Troemner', 'E1 Mass Set (1mg - 200g)', 'SN-TRM-E1-0042', 'Metrology Cabinet A', 1, 365, '2027-04-18', '2026-09-09 11:57:15.378257+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (21, 'EQ-THM-01', 'Reference Pt100 Temperature Probe Standard', 'Fluke Calibration', '1523 Handheld', 'SN-FLK-1523-88', 'Metrology Cabinet A', 1, 365, '2027-05-10', '2026-09-09 11:57:15.378252+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (20, 'EQ-ENV-02', 'Thermal Anemometer (Fume Hood Face Velocity)', 'TSI', 'AccuBalance 8380', 'SN-TSI-8380-09', 'Fume Hood FH-01', 1, 365, '2026-12-15', '2026-09-09 11:57:15.378247+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (19, 'EQ-ENV-01', 'Digital Thermo-Hygrometer (Ambient Temp & RH)', 'Vaisala', 'HM70', 'SN-HM70-3310', 'QC Lab Main Area', 1, 365, '2027-03-01', '2026-09-09 11:57:15.378243+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (17, 'EQ-BUR-03', 'Digital Auto-Burette (0.001 mL)', 'Metrohm', '876 Dosimat', 'SN-876-44120', 'QC Lab Room 101', 1, 365, '2026-11-10', '2026-09-09 11:57:15.378231+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (16, 'EQ-COD-01', 'COD Digestion Block (Dual-Zone 150°C)', 'Thermo Scientific', 'SP012', 'SN-SP012-9981', 'QC Lab Room 101', 1, 365, '2027-02-15', '2026-09-09 11:57:15.37805+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (15, 'TMR-001', 'Digital Calibration Stopwatch / Process Timer', 'Traceable Products', '5004 Precision Timer', 'SN-TMR001-1120', 'Aggregate & Soils Lab - Room 108', 1, 365, '2027-06-20', '2026-08-25 21:57:42.804502+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (14, 'SPL-001', 'Mechanical Riffle Sample Splitter', 'Gilson Company', 'SP-1 Universal', 'SN-SPL001-3049', 'Aggregate & Soils Lab - Room 108', 1, 365, '2027-07-05', '2026-08-25 21:57:42.804464+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (13, 'SEV-SET-01', 'ASTM E11 8-inch Certified Test Sieve Stack', 'W.S. Tyler', '8in Full Height SS Set', 'SN-SEV8820-SET', 'Aggregate & Soils Lab - Room 108', 1, 365, '2027-07-10', '2026-08-25 21:57:42.802935+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (12, 'FEEL-001', 'Precision Straightedge & Feeler Gauge Set', 'Starrett', '270 / 380-12', 'SN-FEEL001-4091', 'Concrete Testing Lab - Room 102', 1, 365, '2027-06-28', '2026-08-25 21:37:36.083359+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (11, 'CTK-002', 'Curing Tank #2 Temperature Monitoring System', 'Gilson Company', 'HM-652', 'SN-CTK002-1102', 'Concrete Curing Room - Water Tank #2', 1, 365, '2027-07-01', '2026-08-25 21:37:36.083335+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (10, 'CAL-002', 'Digital Heavy-Duty Caliper (0-300mm)', 'Mitutoyo', '500-197-30', 'SN-CAL002-8841', 'Concrete Testing Lab - Room 102', 1, 365, '2027-07-04', '2026-08-25 21:37:36.08147+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (9, 'TH-101', 'Precision Digital Reference Thermometer', 'Fluke Calibration', '1523', 'SN-TH101-3310', 'Physical Testing Lab - Room 104', 1, 365, '2027-06-15', '2026-08-25 21:18:24.145398+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (8, 'WB-101', 'Recirculating Hydrostatic Water Bath', 'Humboldt Mfg.', 'H-1390', 'SN-WB101-9012', 'Physical Testing Lab - Room 104', 1, 365, '2027-07-02', '2026-08-25 21:18:24.145389+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (7, 'CAL-001', 'Digital Depth Caliper (0-300mm)', 'Mitutoyo', 'CD-12"CX', 'SN-CAL001-5541', 'Physical Testing Lab - Bench C', 1, 365, '2027-07-01', '2026-08-25 21:18:24.144206+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (6, 'OV-101', 'Forced Air Convection Drying Oven (103-105°C)', 'Thermo Scientific', 'Heratherm OGH100', 'SN-OV101-7720', 'Environmental Chemistry Lab - Room 202', 1, 365, '2027-07-05', '2026-08-25 20:50:39.636872+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (5, 'BAL-002', 'High-Capacity Precision Balance (0.1g)', 'Ohaus', 'Ranger 7000', 'SN-BAL002-3301', 'Physical Testing Lab - Bench C', 1, 180, '2026-12-02', '2026-08-24 15:37:15.24518+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (4, 'BAL-001', 'Micro/Analytical Balance (0.1mg)', 'Mettler Toledo', 'XPR204S', 'SN-BAL001-9931', 'Analytical Chemistry Lab - Bench A', 1, 180, '2026-11-29', '2026-08-24 15:37:15.245176+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (3, 'SHK-04', '8-inch Mechanical Sieve Shaker', 'W.S. Tyler', 'Ro-Tap RX-29', 'SN-SHK04-1092', 'Aggregate & Soils Lab - Room 108', 1, 365, '2027-07-10', '2026-08-24 15:37:15.245172+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (2, 'OV-102', 'Vacuum Drying Oven', 'Hasuc Equipment', 'DHG-9030A', 'SN-OV102-4419', 'Raw Material Quality Lab - Room 204', 1, 365, '2027-07-08', '2026-08-24 15:37:15.24514+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (1, 'CM-400', 'Digital Compression Press', 'Forney Test Equipment', 'CM-400', 'SN-CM400-8812', 'Concrete Testing Lab - Room 102', 1, 365, '2027-07-01', '2026-08-24 15:37:15.243265+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (29, 'DIG-BLOCK-001', 'Hot Block Sample Digestion System', 'Environmental Express', 'AutoBlock Fill', 'EE-AB-2024-8841', 'Trace Metals Analysis Lab 2', 1, 365, '2027-04-08', '2023-10-10 10:43:37.00316+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (30, 'PART-CTR-001', 'ISO Class 7 Airborne Particle Counter', 'Particle Measuring Systems', 'Lasair III 310+', 'PMS-L3-99021', 'Trace Metals Analysis Lab 2', 1, 365, '2027-02-07', '2023-10-10 10:43:37.00316+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (31, 'WTR-SYS-001', 'ASTM Type I Ultrapure Water System', 'Milli-Q / EMD Millipore', 'Milli-Q IQ 7000', 'MQ-IQ7K-77102', 'Trace Metals Analysis Lab 2', 1, 180, '2026-12-09', '2023-10-10 10:43:37.00316+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (32, 'BUR-03', 'Digital Burette', 'Metrohm', '876 Dosimat', 'SN-BUR-03-2026', 'Titration Lab 1', 1, 365, '2027-10-13', '2026-10-13 11:25:24.95933+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (33, 'BOD-300-01', 'BOD Bottle 300 mL', 'Kimble / Wheaton', '300mL Graduated', 'SN-BOD-300-01', 'Incubation Room', 1, 365, '2027-10-13', '2026-10-13 11:25:24.973485+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (34, 'BUR-04', 'Class A 25-mL Burette', 'Brand', 'Class A Glass 25mL', 'SN-BUR-04-2026', 'Titration Lab 1', 1, 365, '2027-10-13', '2026-10-13 11:25:24.974421+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (35, 'EF-250-01', 'Erlenmeyer Flask 250 mL', 'Schott Duran', 'Narrow Neck 250mL', 'SN-EF-250-01', 'Titration Lab 1', 1, 365, '2027-10-13', '2026-10-13 11:25:24.975203+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (36, 'MS-01', 'Magnetic Stirrer with Teflon Stir Bar', 'IKA', 'RCT Basic', 'SN-MS-01-2026', 'Titration Lab 1', 1, 365, '2027-10-13', '2026-10-13 11:25:24.97567+03');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (37, 'SPEC-880-01', 'UV-Vis Spectrophotometer (880 nm)', 'Shimadzu', 'UV-1900i', 'SHM-UV1900-88412', 'QC Wet-Chem & Photometry Room 102', 1, 365, '2027-06-15', '2026-11-19 14:50:08.21522+02');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (38, 'CUV-QZ10-01', 'Matched Quartz Cuvettes (10 mm Pair)', 'Hellma Analytics', '114-10-40', 'HLM-11410-20941', 'QC Wet-Chem & Photometry Room 102', 1, 365, '2027-06-15', '2026-11-19 14:50:08.216907+02');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (39, 'PIP-0505-01', 'Variable Volume Pipette (0.5-5 mL)', 'Eppendorf', 'Research plus 0.5-5 mL', 'EPP-RP5000-77319', 'QC Wet-Chem Bench B-04', 1, 180, '2027-03-10', '2026-11-19 14:50:08.217045+02');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (40, 'ACL-121-01', 'Laboratory Steam Autoclave (121°C)', 'Tuttnauer', '3870EL', 'TUT-3870-55108', 'QC Sample Digestion Room 105', 1, 365, '2027-05-01', '2026-11-19 14:50:08.217117+02');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (41, 'PHM-LAB-01', 'Benchtop pH / Ion Meter', 'Mettler Toledo', 'SevenExcellence S400', 'MT-S400-61904', 'QC Wet-Chem Bench B-02', 1, 180, '2027-04-20', '2026-11-19 14:50:08.217166+02');
INSERT INTO public.equipments OVERRIDING SYSTEM VALUE VALUES (42, 'ICP-OES-01', 'ICP-OES Spectrometer', 'Agilent Technologies', '5800 ICP-OES', 'AGL-5800-30492', 'QC Trace Metals Lab 201', 1, 365, '2027-08-01', '2026-11-19 14:50:08.217213+02');


--
-- Data for Name: form_condition_evals; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (72, 14, 85, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (73, 14, 85, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (74, 14, 85, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (75, 14, 85, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (76, 14, 85, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (77, 14, 86, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (78, 14, 86, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (79, 14, 86, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (80, 14, 86, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (81, 14, 86, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (82, 14, 87, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (83, 14, 87, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (84, 14, 87, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (85, 14, 87, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (86, 14, 87, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (87, 14, 88, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (88, 14, 88, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (89, 14, 88, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (90, 14, 88, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (91, 14, 88, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (92, 14, 89, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (93, 14, 89, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (23, 14, 78, 0, 4530, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (24, 14, 78, 0, 5000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (25, 14, 78, 0, 5015, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (94, 14, 89, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (95, 14, 89, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (96, 14, 89, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (103, 14, 96, 0, 0.3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (104, 14, 96, 0, 0.15, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (105, 14, 96, 0, 0.35, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (106, 14, 96, 0, -0.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (107, 14, 96, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (67, 14, 90, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (68, 14, 90, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (69, 14, 90, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (70, 14, 90, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (71, 14, 90, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (108, 13, 66, 0, 43, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (109, 13, 66, 0, 45, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (110, 13, 66, 0, 45.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (132, 15, 102, 0, 19.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (133, 15, 102, 0, 25, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (134, 15, 102, 0, 22.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (135, 15, 102, 0, 20, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (136, 15, 102, 0, 25.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (137, 15, 103, 0, 65.6, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (138, 15, 103, 0, 65, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (139, 15, 103, 0, 45, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (140, 15, 103, 0, 30, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (141, 15, 103, 0, 29.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (142, 15, 114, 0, 0.49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (143, 15, 114, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (144, 15, 114, 0, 0.51, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (145, 15, 117, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (146, 15, 117, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (147, 15, 117, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (156, 16, 102, 0, 16.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (157, 16, 102, 0, 17, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (158, 16, 102, 0, 21.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (159, 16, 102, 0, 23, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (160, 16, 102, 0, 23.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (161, 16, 103, 0, 29.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (162, 16, 103, 0, 30, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (163, 16, 103, 0, 41.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (164, 16, 103, 0, 60, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (165, 16, 103, 0, 60.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (171, 16, 104, 0, 0.65, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (172, 16, 104, 0, 0.35, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (173, 16, 104, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (174, 16, 104, 0, 0.53, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (175, 16, 104, 0, 0.6, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (188, 16, 131, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (189, 16, 131, 0, 0.49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (190, 16, 131, 0, 0.53, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (191, 16, 128, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (192, 16, 128, 0, 0.49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (193, 16, 128, 0, 0.53, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (194, 16, 130, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (195, 16, 130, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (196, 16, 130, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (197, 17, 102, 0, 16.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (198, 17, 102, 0, 17, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (199, 17, 102, 0, 21.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (200, 17, 102, 0, 23, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (201, 17, 102, 0, 23.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (202, 17, 103, 0, 39.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (203, 17, 103, 0, 40, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (204, 17, 103, 0, 49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (205, 17, 103, 0, 65, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (206, 17, 103, 0, 65.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (207, 17, 104, 0, 0.39, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (208, 17, 104, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (209, 17, 104, 0, 0.53, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (210, 17, 104, 0, 0.6, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (211, 17, 104, 0, 0.61, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (217, 17, 143, 0, 105.3, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (218, 17, 143, 0, 105, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (219, 17, 143, 0, 102, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (220, 17, 143, 0, 95, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (221, 17, 143, 0, 94.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (228, 18, 52, 0, 2.2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (229, 18, 52, 0, 1.72, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (230, 18, 52, 0, 1.75, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (231, 18, 52, 0, 1.8, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (232, 18, 52, 0, 2, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (233, 18, 52, 0, 2.1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (240, 19, 56, 0, 5.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (241, 19, 56, 0, 5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (242, 19, 56, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (243, 19, 57, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (244, 19, 57, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (245, 19, 57, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (246, 19, 57, 0, 20, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (247, 19, 57, 0, 22, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (248, 20, 65, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (249, 20, 65, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (250, 20, 65, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (251, 20, 65, 0, 5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (252, 20, 65, 0, 6, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (253, 21, 102, 0, 19.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (254, 21, 102, 0, 25, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (255, 21, 102, 0, 22.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (256, 21, 102, 0, 20, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (257, 21, 102, 0, 25.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (258, 21, 103, 0, 65.6, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (259, 21, 103, 0, 65, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (260, 21, 103, 0, 45, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (261, 21, 103, 0, 30, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (262, 21, 103, 0, 29.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (266, 21, 117, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (267, 21, 117, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (268, 21, 117, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (269, 21, 114, 0, 0.49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (270, 21, 114, 0, 0.51, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (271, 21, 114, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (272, 22, 102, 0, 17, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (273, 22, 102, 0, 21.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (274, 22, 102, 0, 23, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (275, 22, 102, 0, 16.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (276, 22, 102, 0, 23.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (277, 22, 103, 0, 39.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (278, 22, 103, 0, 40, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (279, 22, 103, 0, 49, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (280, 22, 103, 0, 65, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (281, 22, 103, 0, 65.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (282, 22, 104, 0, 0.6, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (283, 22, 104, 0, 0.39, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (284, 22, 104, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (285, 22, 104, 0, 0.53, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (286, 22, 104, 0, 0.61, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (292, 22, 143, 0, 105.3, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (293, 22, 143, 0, 95, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (294, 22, 143, 0, 105, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (295, 22, 143, 0, 102, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (296, 22, 143, 0, 94.9, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (297, 25, 162, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (298, 25, 162, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (299, 25, 162, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (306, 25, 102, 0, 19.8, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (307, 25, 102, 0, 20, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (308, 25, 102, 0, 23.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (309, 25, 102, 0, 25, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (310, 25, 102, 0, 25.3, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (314, 25, 103, 0, 60.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (315, 25, 103, 0, 60, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (316, 25, 103, 0, 59.7, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (317, 25, 161, 0, 0.57, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (318, 25, 161, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (319, 25, 161, 0, 0.48, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (325, 8, 44, 0, 1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (326, 8, 44, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (327, 8, 44, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (328, 8, 44, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (329, 8, 44, 0, 5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (330, 8, 45, 0, 1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (331, 8, 45, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (332, 8, 45, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (333, 8, 45, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (334, 8, 45, 0, 5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (335, 8, 31, 0, 999, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (336, 8, 31, 0, 1000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (337, 8, 31, 0, 1001, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (338, 8, 30, 0, 999, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (339, 8, 30, 0, 1000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (340, 8, 30, 0, 1001, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (341, 8, 36, 0, 999, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (342, 8, 36, 0, 1000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (343, 8, 36, 0, 1001, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (344, 8, 39, 0, 1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (345, 8, 39, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (346, 8, 39, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (349, 8, 43, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (350, 8, 43, 0, 1, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (351, 8, 41, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (352, 8, 41, 0, 1, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (353, 8, 29, 0, 999, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (354, 8, 29, 0, 1000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (355, 8, 29, 0, 1001, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (356, 8, 38, 0, 1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (357, 8, 38, 0, 2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (358, 8, 38, 0, 3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (359, 8, 38, 0, 4, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (360, 8, 38, 0, 5, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (361, 8, 40, 0, 1, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (362, 8, 40, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (369, 26, 52, 0, 2.2, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (370, 26, 52, 0, 1.72, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (371, 26, 52, 0, 1.75, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (372, 26, 52, 0, 2, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (373, 26, 52, 0, 2.1, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (374, 26, 52, 0, 1.8, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (375, 27, 78, 0, 5015, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (376, 27, 78, 0, 4530, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (377, 27, 78, 0, 5000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (453, 27, 172, 0, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (454, 27, 172, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (455, 27, 172, 0, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (456, 27, 172, 0, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (457, 27, 172, 0, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (458, 27, 172, 1, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (459, 27, 172, 1, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (460, 27, 172, 1, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (461, 27, 172, 1, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (462, 27, 172, 1, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (463, 27, 172, 2, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (464, 27, 172, 2, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (465, 27, 172, 2, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (466, 27, 172, 2, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (467, 27, 172, 2, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (468, 27, 172, 3, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (469, 27, 172, 3, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (470, 27, 172, 3, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (471, 27, 172, 3, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (472, 27, 172, 3, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (473, 27, 172, 4, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (474, 27, 172, 4, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (475, 27, 172, 4, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (476, 27, 172, 4, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (477, 27, 172, 4, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (478, 27, 172, 5, -225, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (479, 27, 172, 5, 1995, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (480, 27, 172, 5, 2000, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (481, 27, 172, 5, 2004, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (482, 27, 172, 5, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (483, 27, 96, 0, 0.3, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (484, 27, 96, 0, -0.5, 0, 0, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (485, 27, 96, 0, 0.15, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (486, 27, 96, 0, 0, 1, 1, true, NULL);
INSERT INTO public.form_condition_evals OVERRIDING SYSTEM VALUE VALUES (487, 27, 96, 0, 0.35, 0, 0, true, NULL);


--
-- Data for Name: form_eval_params; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_eval_params VALUES (1, 1, 3, 0, 1288.87, 1288.87, true);
INSERT INTO public.form_eval_params VALUES (1, 1, 6, 0, 434.54, NULL, false);
INSERT INTO public.form_eval_params VALUES (1, 1, 7, 0, 433.234, NULL, false);
INSERT INTO public.form_eval_params VALUES (1, 1, 8, 0, 3, NULL, false);
INSERT INTO public.form_eval_params VALUES (1, 1, 9, 0, 645, NULL, false);
INSERT INTO public.form_eval_params VALUES (1, 1, 10, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (1, 1, 11, 0, 643.87, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 3, 0, 1100.74, 1100.74, true);
INSERT INTO public.form_eval_params VALUES (2, 1, 6, 0, 645.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 7, 0, 455.34, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 8, 0, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 9, 0, 546.89, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 10, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (2, 1, 11, 0, 433.45, NULL, false);
INSERT INTO public.form_eval_params VALUES (3, 2, 1, 0, 456.5, 456.5, true);
INSERT INTO public.form_eval_params VALUES (3, 2, 12, 0, 756.7, NULL, false);
INSERT INTO public.form_eval_params VALUES (3, 2, 13, 0, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (3, 2, 14, 0, 456.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (4, 2, 1, 0, 45.545, 45.545, true);
INSERT INTO public.form_eval_params VALUES (4, 2, 12, 0, 45.545, NULL, false);
INSERT INTO public.form_eval_params VALUES (4, 2, 13, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (4, 2, 14, 0, 65.645, NULL, false);
INSERT INTO public.form_eval_params VALUES (5, 3, 1, 0, 259073, 259073, true);
INSERT INTO public.form_eval_params VALUES (5, 3, 2, 0, 1024.01, 1024.01, true);
INSERT INTO public.form_eval_params VALUES (5, 3, 3, 0, 567.47, NULL, false);
INSERT INTO public.form_eval_params VALUES (5, 3, 19, 0, 456.54, NULL, false);
INSERT INTO public.form_eval_params VALUES (6, 3, 1, 0, 2501.47, 2501.47, true);
INSERT INTO public.form_eval_params VALUES (6, 3, 2, 0, 100.427, 100.427, true);
INSERT INTO public.form_eval_params VALUES (6, 3, 3, 0, 45.75, NULL, false);
INSERT INTO public.form_eval_params VALUES (6, 3, 19, 0, 54.677, NULL, false);
INSERT INTO public.form_eval_params VALUES (7, 4, 1, 0, 459.962, 459.962, true);
INSERT INTO public.form_eval_params VALUES (7, 4, 21, 0, 346.45, NULL, false);
INSERT INTO public.form_eval_params VALUES (7, 4, 22, 0, 56.756, NULL, false);
INSERT INTO public.form_eval_params VALUES (8, 4, 1, 0, 192.112, 192.112, true);
INSERT INTO public.form_eval_params VALUES (8, 4, 21, 0, 56.756, NULL, false);
INSERT INTO public.form_eval_params VALUES (8, 4, 22, 0, 67.678, NULL, false);
INSERT INTO public.form_eval_params VALUES (9, 5, 2, 0, 379.299, 379.299, true);
INSERT INTO public.form_eval_params VALUES (9, 5, 24, 0, 645.65, NULL, false);
INSERT INTO public.form_eval_params VALUES (9, 5, 25, 0, 56.474, NULL, false);
INSERT INTO public.form_eval_params VALUES (10, 5, 2, 0, 1140.74, 1140.74, true);
INSERT INTO public.form_eval_params VALUES (10, 5, 24, 0, 564.576, NULL, false);
INSERT INTO public.form_eval_params VALUES (10, 5, 25, 0, 858.456, NULL, false);
INSERT INTO public.form_eval_params VALUES (11, 6, 4, 0, 304.317, 304.317, true);
INSERT INTO public.form_eval_params VALUES (11, 6, 27, 0, 456.476, NULL, false);
INSERT INTO public.form_eval_params VALUES (12, 6, 4, 0, 4304.44, 4304.44, true);
INSERT INTO public.form_eval_params VALUES (12, 6, 27, 0, 6456.65, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 28, 0, 494.829, 494.829, true);
INSERT INTO public.form_eval_params VALUES (13, 7, 29, 0, 567.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 30, 0, 345.357, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 30, 1, 564.564, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 30, 2, 574.567, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 31, 0, 5674, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 36, 0, 456.867, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 36, 1, 456.566, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 36, 2, 756.75, NULL, false);
INSERT INTO public.form_eval_params VALUES (13, 7, 37, 0, 2788250, 2788250, true);
INSERT INTO public.form_eval_params VALUES (13, 7, 37, 1, 2910940, 2910940, true);
INSERT INTO public.form_eval_params VALUES (13, 7, 37, 2, 4619870, 4619870, true);
INSERT INTO public.form_eval_params VALUES (13, 7, 38, 0, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 28, 0, 74.7087, 74.7087, true);
INSERT INTO public.form_eval_params VALUES (15, 7, 29, 0, 64.5657, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 30, 0, 64.564, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 30, 1, 73.4568, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 30, 2, 67.347, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 30, 3, 93.467, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 31, 0, 45.345, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 36, 0, 85.4342, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 36, 1, 89.7366, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 36, 2, 78.4335, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 36, 3, 54.5357, NULL, false);
INSERT INTO public.form_eval_params VALUES (15, 7, 37, 0, 8042.63, 8042.63, true);
INSERT INTO public.form_eval_params VALUES (15, 7, 37, 1, 8811.89, 8811.89, true);
INSERT INTO public.form_eval_params VALUES (15, 7, 37, 2, 7904.87, 7904.87, true);
INSERT INTO public.form_eval_params VALUES (15, 7, 37, 3, 8507.68, 8507.68, true);
INSERT INTO public.form_eval_params VALUES (15, 7, 38, 0, 4, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 46, 0, 150.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 47, 0, 149.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 48, 0, 300.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 49, 0, 299.9, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 50, 0, 785.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (16, 10, 51, 0, 44.4, 44.4, true);
INSERT INTO public.form_eval_params VALUES (16, 10, 52, 0, 2, 2, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 56, 0, 3.27, 3.27, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 53, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 53, 1, 0.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 53, 2, 0.25, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 53, 3, 0.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 54, 0, 25, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 54, 1, 13, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 54, 2, 6, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 54, 3, 5, NULL, false);
INSERT INTO public.form_eval_params VALUES (17, 11, 55, 0, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 57, 0, 4, 4, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 58, 0, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 58, 1, 26, 26, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 58, 2, 24, 24, true);
INSERT INTO public.form_eval_params VALUES (17, 11, 58, 3, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 65, 0, 5, 5, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 59, 0, 12.4502, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 59, 1, 11.8905, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 59, 2, 13.1104, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 59, 3, 12.0231, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 59, 4, 12.7844, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 60, 0, 17.4502, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 60, 1, 16.8905, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 60, 2, 18.1104, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 60, 3, 17.0231, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 60, 4, 17.7844, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 61, 0, 17.4302, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 61, 1, 16.8715, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 61, 2, 18.0894, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 61, 3, 17.0011, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 61, 4, 17.7664, NULL, false);
INSERT INTO public.form_eval_params VALUES (18, 12, 62, 0, 0.4, 0.4, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 62, 1, 0.38, 0.38, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 62, 2, 0.42, 0.42, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 62, 3, 0.44, 0.44, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 62, 4, 0.36, 0.36, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 63, 0, 0.4, 0.4, true);
INSERT INTO public.form_eval_params VALUES (18, 12, 64, 0, 0.032, 0.032, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 72, 0, 51.0, 51, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 73, 0, 2.312, 2.312, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 73, 1, 2.298, 2.298, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 73, 2, 2.325, 2.325, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 73, 3, 2.305, 2.305, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 74, 0, 0.47, 0.47, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 75, 0, 4, 4, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 76, 0, 93.9, 93.9, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 66, 3, 51.6, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 67, 0, 1201.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 67, 1, 1195.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 67, 2, 1210.6, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 77, 0, 93.9928, 93.9928, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 77, 1, 93.4131, 93.4131, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 77, 2, 94.5100, 94.51, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 77, 3, 93.6974, 93.6974, true);
INSERT INTO public.form_eval_params VALUES (19, 13, 66, 0, 52.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 66, 1, 49.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 66, 2, 50.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 67, 3, 1204.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 68, 0, 1206.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 68, 1, 1202.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 68, 2, 1215.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 68, 3, 1210.9, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 69, 0, 687.3, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 69, 1, 681.9, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 69, 2, 694.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (19, 13, 69, 3, 688.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 78, 0, 5015, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 79, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 80, 0, 250, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 81, 0, 2000, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 82, 0, 3500, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 83, 0, 4510, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 84, 0, 5010, NULL, false);
INSERT INTO public.form_eval_params VALUES (20, 14, 85, 0, 0, 0, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 86, 0, 250, 250, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 87, 0, 1750, 1750, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 88, 0, 1500, 1500, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 89, 0, 1010, 1010, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 90, 0, 500, 500, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 91, 0, 100, 100, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 92, 0, 95, 95, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 93, 0, 60, 60, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 94, 0, 30, 30, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 95, 0, 10.1, 10.1, true);
INSERT INTO public.form_eval_params VALUES (20, 14, 96, 0, 0.10, 0.1, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 103, 0, 48.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 107, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 107, 1, 10.04, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 107, 2, 20.06, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 108, 0, 10.04, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 108, 1, 20.06, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 108, 2, 30.09, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 109, 0, 10.04, 10.04, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 109, 1, 10.02, 10.02, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 109, 2, 10.03, 10.03, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 110, 0, 0.016667, 0.016667, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 111, 0, 0.099604, 0.099604, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 111, 1, 0.099802, 0.099802, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 111, 2, 0.099703, 0.099703, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 112, 0, 0.099703, 0.099703, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 113, 0, 0.000099, 0.000099, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 114, 0, 0.10, 0.1, true);
INSERT INTO public.form_eval_params VALUES (21, 15, 115, 0, 1.2258, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 116, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 116, 1, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 116, 2, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (21, 15, 117, 0, 3, 3, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 126, 0, 0.0416734, 0.0416734, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 127, 0, 0.250040, 0.25004, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 128, 0, 0.0638, 0.0638, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 129, 0, 0.02, 0.02, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 130, 0, 3, 3, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 131, 0, 0.200, 0.2, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 132, 0, 10.00, 10, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 133, 0, 0.041700, 0.0417, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 135, 0, 0.0417, 0.0417, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 136, 0, 0.2500, 0.25, true);
INSERT INTO public.form_eval_params VALUES (23, 17, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 103, 0, 52, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 104, 0, 0.51, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 137, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 138, 0, 14.85, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 139, 0, 13.65, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 140, 0, 8.6, NULL, false);
INSERT INTO public.form_eval_params VALUES (23, 17, 141, 0, 0.1002, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 103, 0, 48.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 104, 0, 0.51, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 118, 0, 14.2851, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 119, 0, 26.5448, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 120, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 121, 0, 0.2502, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 122, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 123, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 123, 1, 10.02, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 123, 2, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 124, 0, 10.02, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 124, 1, 20, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 124, 2, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (22, 16, 125, 0, 10.02, 10.02, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 125, 1, 9.98, 9.98, true);
INSERT INTO public.form_eval_params VALUES (22, 16, 125, 2, 10, 10, true);
INSERT INTO public.form_eval_params VALUES (23, 17, 105, 0, 96.2, 96.2, true);
INSERT INTO public.form_eval_params VALUES (23, 17, 143, 0, 100.200000, 100.2, true);
INSERT INTO public.form_eval_params VALUES (24, 18, 46, 0, 150.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (24, 18, 47, 0, 149.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (24, 18, 48, 0, 300.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (24, 18, 49, 0, 299.9, NULL, false);
INSERT INTO public.form_eval_params VALUES (24, 18, 50, 0, 785.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (24, 18, 51, 0, 44.4, 44.4, true);
INSERT INTO public.form_eval_params VALUES (24, 18, 52, 0, 2, 2, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 53, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 53, 1, 0.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 53, 2, 0.25, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 53, 3, 0.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 54, 0, 25, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 54, 1, 13, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 54, 2, 6, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 54, 3, 5, NULL, false);
INSERT INTO public.form_eval_params VALUES (25, 19, 55, 0, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 56, 0, 3.27, 3.27, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 57, 0, 4, 4, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 58, 0, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 58, 1, 26, 26, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 58, 2, 24, 24, true);
INSERT INTO public.form_eval_params VALUES (25, 19, 58, 3, 25, 25, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 59, 0, 12.4502, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 59, 1, 11.8905, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 59, 2, 13.1104, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 59, 3, 12.0231, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 59, 4, 12.7844, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 60, 0, 17.4502, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 60, 1, 16.8905, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 60, 2, 18.1104, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 60, 3, 17.0231, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 60, 4, 17.7844, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 61, 0, 17.4302, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 61, 1, 16.8715, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 61, 2, 18.0894, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 61, 3, 17.0011, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 61, 4, 17.7664, NULL, false);
INSERT INTO public.form_eval_params VALUES (26, 20, 62, 0, 0.4, 0.4, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 62, 1, 0.38, 0.38, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 62, 2, 0.42, 0.42, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 62, 3, 0.44, 0.44, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 62, 4, 0.36, 0.36, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 63, 0, 0.4, 0.4, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 64, 0, 0.032, 0.032, true);
INSERT INTO public.form_eval_params VALUES (26, 20, 65, 0, 5, 5, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 103, 0, 48.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 107, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 107, 1, 10.04, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 107, 2, 20.06, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 108, 0, 10.04, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 108, 1, 20.06, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 108, 2, 30.09, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 115, 0, 1.2258, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 116, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 116, 1, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 116, 2, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (27, 21, 109, 0, 10.04, 10.04, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 109, 1, 10.02, 10.02, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 109, 2, 10.03, 10.03, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 110, 0, 0.016667, 0.016667, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 111, 0, 0.099604, 0.099604, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 111, 1, 0.099802, 0.099802, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 111, 2, 0.099703, 0.099703, true);
INSERT INTO public.form_eval_params VALUES (28, 22, 105, 0, 96.2, 96.2, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 113, 0, 0.000099, 0.000099, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 114, 0, 0.10, 0.1, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 117, 0, 3, 3, true);
INSERT INTO public.form_eval_params VALUES (27, 21, 149, 0, 0.099703, 0.099703, true);
INSERT INTO public.form_eval_params VALUES (28, 22, 143, 0, 100.200000, 100.2, true);
INSERT INTO public.form_eval_params VALUES (28, 22, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 103, 0, 52, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 104, 0, 0.51, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 137, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 138, 0, 14.85, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 139, 0, 13.65, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 140, 0, 8.6, NULL, false);
INSERT INTO public.form_eval_params VALUES (28, 22, 149, 0, 0.1002, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 152, 0, 200, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 153, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 154, 0, 18.45, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 155, 0, 0.025, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 156, 0, 0.05, NULL, false);
INSERT INTO public.form_eval_params VALUES (29, 23, 157, 0, 18.40, 18.4, true);
INSERT INTO public.form_eval_params VALUES (30, 24, 156, 0, 0.05, 0.05, true);
INSERT INTO public.form_eval_params VALUES (30, 24, 153, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (30, 24, 154, 0, 0.05, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 102, 0, 21.5, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 103, 0, 45, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 150, 0, 0.025, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 158, 0, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 159, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 159, 1, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 159, 2, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 155, 0, 0.0250, 0.025, true);
INSERT INTO public.form_eval_params VALUES (31, 25, 160, 0, 10.02, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 160, 1, 10, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 160, 2, 10.01, NULL, false);
INSERT INTO public.form_eval_params VALUES (31, 25, 162, 0, 3, 3, true);
INSERT INTO public.form_eval_params VALUES (31, 25, 163, 0, 10.02, 10.02, true);
INSERT INTO public.form_eval_params VALUES (31, 25, 163, 1, 10, 10, true);
INSERT INTO public.form_eval_params VALUES (31, 25, 163, 2, 10.01, 10.01, true);
INSERT INTO public.form_eval_params VALUES (31, 25, 161, 0, 0.10, 0.1, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 38, 0, 4, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 39, 0, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 39, 1, 3, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 29, 0, 53.453, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 30, 0, 63.4345, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 30, 1, 65.456, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 30, 2, 66.423, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 31, 0, 45.6456, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 36, 0, 34.5345, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 36, 1, 45.6456, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 36, 2, 84.57, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 39, 2, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 40, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 40, 1, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 40, 2, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 41, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 45, 0, 1, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 45, 1, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 45, 3, 2, NULL, false);
INSERT INTO public.form_eval_params VALUES (14, 8, 28, 0, 65.10, 65.1, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 37, 0, 4969.11, 4969.11, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 37, 1, 5585.34, 5585.34, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 37, 2, 7411.76, 7411.76, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 42, 0, 1, 1, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 43, 0, 1, 1, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 43, 1, 1, 1, true);
INSERT INTO public.form_eval_params VALUES (14, 8, 43, 2, 1, 1, true);
INSERT INTO public.form_eval_params VALUES (32, 26, 50, 0, 785.4, NULL, false);
INSERT INTO public.form_eval_params VALUES (32, 26, 170, 0, 150.2, NULL, false);
INSERT INTO public.form_eval_params VALUES (32, 26, 170, 1, 149.8, NULL, false);
INSERT INTO public.form_eval_params VALUES (32, 26, 170, 2, 300.1, NULL, false);
INSERT INTO public.form_eval_params VALUES (32, 26, 170, 3, 299.9, NULL, false);
INSERT INTO public.form_eval_params VALUES (32, 26, 51, 0, 44.4, 44.4, true);
INSERT INTO public.form_eval_params VALUES (32, 26, 52, 0, 2, 2, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 78, 0, 5015, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 0, 0, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 1, 250, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 2, 2000, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 3, 3500, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 4, 4510, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 171, 5, 5010, NULL, false);
INSERT INTO public.form_eval_params VALUES (33, 27, 96, 0, 0.10, 0.1, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 0, 0, 0, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 1, 250, 250, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 2, 1750, 1750, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 3, 1500, 1500, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 4, 1010, 1010, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 172, 5, 500, 500, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 173, 0, 100, 100, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 173, 1, 95, 95, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 173, 2, 60, 60, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 173, 3, 30, 30, true);
INSERT INTO public.form_eval_params VALUES (33, 27, 173, 4, 10.1, 10.1, true);


--
-- Data for Name: form_evals; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (1, 1, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (2, 1, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (3, 2, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (4, 2, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (5, 3, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (6, 3, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (7, 4, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (8, 4, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (9, 5, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (10, 5, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (11, 6, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (12, 6, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (13, 7, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (14, 8, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (15, 7, 'Test Case 2');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (16, 10, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (17, 11, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (19, 13, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (20, 14, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (18, 12, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (21, 15, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (22, 16, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (23, 17, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (24, 18, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (25, 19, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (26, 20, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (27, 21, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (28, 22, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (29, 23, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (30, 24, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (31, 25, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (32, 26, 'Test Case 1');
INSERT INTO public.form_evals OVERRIDING SYSTEM VALUE VALUES (33, 27, 'Test Case 1');


--
-- Data for Name: form_groups; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (1, 'Testing Form A', 'Description Testing Form A', true, 1);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (2, 'Testing Form B', 'Description Testing Form B', true, 2);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (3, 'Testing Form C', 'Description Testing Form C', true, 3);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (4, 'Testing Form D', 'Description Testing Form D', true, 4);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (5, 'Testing Form E', 'Description Testing Form E', true, 5);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (6, 'Testing Form F', 'Description Testing Form F', true, 6);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (8, 'Testing Form G', 'Description Testing Form G', true, 7);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (10, 'Total Suspended Solids (TSS)', 'WASTEWATER EFFLUENT ANALYSIS form', true, 9);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (11, 'Loss on Drying (LOD)', 'Excepturi beatae quibusdam', true, 10);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (12, 'Pavement Core Analysis', 'Officia dignissimos tempora commodi', true, 11);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (9, 'Concrete Compressive Strength', 'Description of Concrete Compressive Strength form', true, 8);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (13, 'Aggregate Analysis', 'Officia dignissimos tempora commodi', true, 12);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (14, 'Molarity of Ferrous Ammonium Sulfate (FAS)', 'Standardization & molarity determination of Ferrous Ammonium Sulfate (FAS)', true, 13);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (15, 'Molarity of COD Digestion Solution (K2Cr2O7)', 'Molarity Verification of COD Digestion Solution (K2Cr2O7)', true, 14);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (16, 'Chemical Oxygen Demand (COD) - Closed Reflux', 'Chemical Oxygen Demand (COD) - Closed Reflux, Titrimetric Method', true, 15);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (17, 'Dissolved Oxygen (DO)', 'Donec lobortis risus a elit. Etiam tempor.', true, 16);
INSERT INTO public.form_groups OVERRIDING SYSTEM VALUE VALUES (18, 'Normality of Sodium Thiosulfate', 'Standardization & normality determination of Sodium Thiosulfate', true, 17);


--
-- Data for Name: form_param_values; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_param_values VALUES (1, 6, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (1, 7, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (1, 8, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (1, 9, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 4, 5);
INSERT INTO public.form_param_values VALUES (1, 10, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 5, 6);
INSERT INTO public.form_param_values VALUES (1, 3, 0, true, '// [param_aa], [param_ab], [param_ac], [param_ad], [param_ae], [param_af]
IF([param_ac] < 3, [param_aa] + [param_ab], [param_ad] + [param_ae] + [param_af])', 'param_aa,param_ab,param_ac,param_ad,param_ae,param_af', NULL, false, NULL, NULL, false, NULL, 7, 1);
INSERT INTO public.form_param_values VALUES (2, 12, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (2, 13, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (2, 14, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (2, 1, 0, true, '// [param_ba], [param_bb], [param_bc]
IF([param_bb] == 1, [param_ba], [param_bc])', 'param_ba,param_bb,param_bc', NULL, false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (3, 1, 0, true, '// [test_b], [test_c], [param_cd]
[test_c] * [param_cd]', 'param_cd,test_c', NULL, false, NULL, NULL, false, NULL, 3, 1);
INSERT INTO public.form_param_values VALUES (3, 2, 0, true, '// [test_a], [test_c], [param_cd]
[test_c] + [param_cd]', 'param_cd,test_c', NULL, false, NULL, NULL, false, NULL, 4, 2);
INSERT INTO public.form_param_values VALUES (3, 3, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (3, 19, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (4, 1, 0, true, '// [param_db], [param_dc]
[param_db] + 2 * [param_dc]', 'param_db,param_dc', NULL, false, NULL, NULL, false, NULL, 3, 1);
INSERT INTO public.form_param_values VALUES (4, 21, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (4, 22, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (5, 2, 0, true, '// [param_eb], [param_ec]
[param_eb] / 2 + [param_ec]', 'param_eb,param_ec', NULL, false, NULL, NULL, false, NULL, 3, 1);
INSERT INTO public.form_param_values VALUES (5, 24, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (5, 25, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (6, 4, 0, true, '// [param_fb]
[param_fb] * 2 / 3', 'param_fb', NULL, false, NULL, NULL, false, NULL, 2, 1);
INSERT INTO public.form_param_values VALUES (6, 27, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (7, 28, 0, true, '// [[test_j]], [test_k], [pga], [[pgb]], [[pgd]], [pgc]
AVG([[pgb]])', 'pgb', NULL, false, NULL, NULL, false, NULL, 5, 1);
INSERT INTO public.form_param_values VALUES (7, 29, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 3, 5);
INSERT INTO public.form_param_values VALUES (7, 30, 0, false, NULL, NULL, 'arr5', false, NULL, NULL, false, NULL, 4, 6);
INSERT INTO public.form_param_values VALUES (7, 31, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 7, 8);
INSERT INTO public.form_param_values VALUES (7, 36, 0, false, NULL, NULL, 'arr5', false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (7, 37, 0, true, '// [test_g], [test_k], [pga], [[pgb]], [[pgd]], [pgc]
[[pgb]] * [pga] + [[pgd]] * [pgc]', 'pga,pgb,pgc,pgd', NULL, false, NULL, NULL, false, NULL, 8, 2);
INSERT INTO public.form_param_values VALUES (7, 38, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (9, 28, 0, true, '// [[test_j]], [test_k], [pga], [[pgb]], [[pgd]], [pgc]
AVG([[pgb]])', 'pgb', NULL, false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (9, 29, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (9, 30, 0, false, NULL, NULL, 'arr5', false, NULL, NULL, false, NULL, 3, 5);
INSERT INTO public.form_param_values VALUES (9, 31, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (9, 36, 0, false, NULL, NULL, 'arr5', false, NULL, NULL, false, NULL, 5, 6);
INSERT INTO public.form_param_values VALUES (9, 37, 0, true, '// [test_g], [test_k], [pga], [[pgb]], [[pgd]], [pgc]
[[pgb]] * [pga] + [[pgd]] * [pgc]', 'pga,pgb,pgc,pgd', NULL, false, NULL, NULL, false, NULL, 7, 2);
INSERT INTO public.form_param_values VALUES (9, 38, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (1, 11, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (7, 41, 0, false, NULL, NULL, NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (8, 42, 0, true, '// [test_g], [test_h], [[test_j]], [test_k], [pga], [pgc], [[pgb]], [[pgd]], [[pge]], [[pgf]]
IF([test_h],0,1) // equivalent for NOT', 'test_h', NULL, false, NULL, NULL, false, NULL, 2, 5);
INSERT INTO public.form_param_values VALUES (10, 51, 0, true, '// [mco_d1], [mco_d2], [mco_h1], [mco_h2], [mco_P]
pi = 3.141592653589793;
d = ([mco_d1] + [mco_d2]) / 2;
// h = ([mco_h1] + [mco_h2]) / 2;
A = pi * (d / 2)^2;
sigma = ([mco_P] * 1000) / A;
ROUND(sigma, 1)', 'mco_d1,mco_d2,mco_P', '', false, NULL, NULL, false, NULL, 7, 1);
INSERT INTO public.form_param_values VALUES (10, 50, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (10, 49, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 6);
INSERT INTO public.form_param_values VALUES (10, 52, 0, true, '// [mco_d1], [mco_d2], [mco_h1], [mco_h2], [mco_P], [mco_sigma]
d = ([mco_d1] + [mco_d2]) / 2;
h = ([mco_h1] + [mco_h2]) / 2;
R = h / d;
ROUND(R, 1)', 'mco_d1,mco_d2,mco_h1,mco_h2', '', false, NULL, NULL, false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (10, 46, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (10, 47, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (10, 48, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 5);
INSERT INTO public.form_param_values VALUES (11, 55, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_RSD], [tss_n]
tss = AVG([[tss_Xi]]);
IF(tss >= 10, ROUND(tss), ROUND(tss, 1))', 'tss_Xi', '', false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (11, 53, 0, false, '', '', 'col1', false, NULL, NULL, false, NULL, 1, 5);
INSERT INTO public.form_param_values VALUES (11, 56, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_X], [tss_n]
// Squared deviations from the mean
sdm = ([[tss_Xi]] - [tss_X])^2;
//Sample Standard Deviation
s = SQRT(SUM(sdm) / ([tss_n] - 1));
rsd = (s / [tss_X]) * 100;
ROUND(rsd, 2)', 'tss_n,tss_X,tss_Xi', '', false, NULL, NULL, false, NULL, 6, 2);
INSERT INTO public.form_param_values VALUES (11, 54, 0, false, '', '', 'col1', false, NULL, NULL, false, NULL, 2, 6);
INSERT INTO public.form_param_values VALUES (11, 57, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_X], [tss_RSD]
COUNT([[tss_Xi]])', 'tss_Xi', '', false, NULL, NULL, false, NULL, 5, 3);
INSERT INTO public.form_param_values VALUES (11, 58, 0, true, '// [[tss_V]], [[tss_W]], [tss_X], [tss_RSD], [tss_n]
[[tss_W]] / [[tss_V]]', 'tss_V,tss_W', '', false, NULL, NULL, false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (12, 60, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 2, 6);
INSERT INTO public.form_param_values VALUES (12, 65, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_X], [lod_s]
COUNT([[lod_i]])', 'lod_i', '', false, NULL, NULL, false, NULL, 6, 4);
INSERT INTO public.form_param_values VALUES (12, 59, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 1, 5);
INSERT INTO public.form_param_values VALUES (12, 61, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 3, 7);
INSERT INTO public.form_param_values VALUES (12, 62, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [lod_X], [lod_s], [lod_n]
sm = (([[lod_m1]] - [[lod_m2]]) / ([[lod_m1]] - [[lod_m0]])) * 100;
ROUND(sm, 2)', 'lod_m0,lod_m1,lod_m2', '', false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (8, 29, 0, false, NULL, '', NULL, true, '[value] >= 1000', ' >= 1000', false, NULL, 6, 9);
INSERT INTO public.form_param_values VALUES (8, 41, 0, false, NULL, '', NULL, true, '[value] == 0', '== No', true, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (8, 44, 0, false, NULL, '', NULL, true, '[value] != 2', 'not ''Item ME2''', false, NULL, 4, 7);
INSERT INTO public.form_param_values VALUES (8, 45, 0, false, NULL, '', NULL, true, '[value] != 2', 'not ''Item ME2''', false, NULL, 5, 8);
INSERT INTO public.form_param_values VALUES (8, 31, 0, false, NULL, '', NULL, true, '[value] >= 1000', '>= 1000', false, NULL, 7, 10);
INSERT INTO public.form_param_values VALUES (8, 30, 0, false, NULL, '', 'arr5', true, '[value] >= 1000', '>= 1000', true, NULL, 8, 11);
INSERT INTO public.form_param_values VALUES (8, 36, 0, false, NULL, '', 'arr5', true, '[value] >= 1000', '>= 1000', false, NULL, 10, 12);
INSERT INTO public.form_param_values VALUES (8, 39, 0, false, NULL, '', 'arr5', true, '[value] != 2', 'not ''Item GEB''', false, NULL, 11, 13);
INSERT INTO public.form_param_values VALUES (8, 38, 0, false, NULL, '', NULL, true, '[value] != 2', 'not ''Item KB''', false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (8, 40, 0, false, NULL, '', 'arr5', true, '[value] == 0', '== No', true, NULL, 12, 14);
INSERT INTO public.form_param_values VALUES (12, 64, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_X], [lod_n]
sdm = ([[lod_i]] - [lod_X])^2;
s = SQRT(SUM(sdm) / ([lod_n] - 1));
ROUND(s, 3)', 'lod_i,lod_n,lod_X', '', false, NULL, NULL, false, NULL, 7, 3);
INSERT INTO public.form_param_values VALUES (12, 63, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_s], [lod_n]
mm = AVG([[lod_i]]);
ROUND(mm, 2)', 'lod_i', '', false, NULL, NULL, false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (13, 77, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_MC]], [pca_s_c], [pca_n]
gmm = 2.460;
gmb = [[pca_A]] / ([[pca_B]] - [[pca_C]]);
ci = (gmb / gmm) * 100;
ROUND(ci, 4)', 'pca_A,pca_B,pca_C', '', false, NULL, NULL, false, NULL, 7, 3);
INSERT INTO public.form_param_values VALUES (13, 72, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_MC]], [pca_s_c], [pca_n]
mh = AVG([[pca_H]]);
ROUND(mh, 1)', 'pca_H', '', false, NULL, NULL, false, NULL, 2, 1);
INSERT INTO public.form_param_values VALUES (13, 73, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_MC]], [pca_s_c], [pca_n]
gmb = [[pca_A]] / ([[pca_B]] - [[pca_C]]);
ROUND(gmb, 3)', 'pca_A,pca_B,pca_C', '', false, NULL, NULL, false, NULL, 6, 2);
INSERT INTO public.form_param_values VALUES (13, 76, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_C_i]], [pca_s_c], [pca_n]
mc = AVG([[pca_C_i]]);
ROUND(mc, 1)', 'pca_C_i', NULL, false, NULL, NULL, false, NULL, 8, 4);
INSERT INTO public.form_param_values VALUES (13, 74, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_C_i]], [pca_MC], [pca_n]
sdm = ([[pca_C_i]] - [pca_MC])^2;
s = SQRT(SUM(sdm) / ([pca_n] - 1));
ROUND(s, 2)
', 'pca_C_i,pca_MC,pca_n', NULL, false, NULL, NULL, false, NULL, 10, 5);
INSERT INTO public.form_param_values VALUES (13, 75, 0, true, '// [[pca_H]], [[pca_A]], [[pca_B]], [[pca_C]], [[pca_G_mb]], [pca_MH], [[pca_C_i]], [pca_MC], [pca_s_c]
COUNT([[pca_C_i]])', 'pca_C_i', NULL, false, NULL, NULL, false, NULL, 9, 6);
INSERT INTO public.form_param_values VALUES (13, 67, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 3, 8);
INSERT INTO public.form_param_values VALUES (13, 68, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 4, 9);
INSERT INTO public.form_param_values VALUES (13, 69, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 5, 10);
INSERT INTO public.form_param_values VALUES (14, 81, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 8, 4);
INSERT INTO public.form_param_values VALUES (14, 80, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 3);
INSERT INTO public.form_param_values VALUES (14, 78, 0, false, NULL, '', NULL, true, '[value] >= 5000.0', '>= 5000.0', false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (14, 79, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (14, 86, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_3_4_inch] - [saa_cw_1_inch]', 'saa_cw_1_inch,saa_cw_3_4_inch', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 6, 9);
INSERT INTO public.form_param_values VALUES (14, 87, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_4] - [saa_cw_3_4_inch]', 'saa_cw_3_4_inch,saa_cw_no_4', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 9, 10);
INSERT INTO public.form_param_values VALUES (14, 82, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 11, 5);
INSERT INTO public.form_param_values VALUES (14, 88, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_40] - [saa_cw_no_4]', 'saa_cw_no_4,saa_cw_no_40', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 12, 11);
INSERT INTO public.form_param_values VALUES (14, 83, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 14, 6);
INSERT INTO public.form_param_values VALUES (14, 84, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 17, 7);
INSERT INTO public.form_param_values VALUES (14, 91, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss]
ppi = (1 - [saa_cw_1_inch] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_1_inch,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 4, 14);
INSERT INTO public.form_param_values VALUES (14, 96, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200]
loss = (([saa_M_initial] - [saa_cw_pan]) / [saa_M_initial]) * 100;
ROUND(loss, 2)', 'saa_cw_pan,saa_M_initial', NULL, true, '[value] >= 0 && [value] <= 0.30', '>= 0 and <= 0.30', false, NULL, 19, 19);
INSERT INTO public.form_param_values VALUES (14, 92, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss]
ppi = (1 - [saa_cw_3_4_inch] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_3_4_inch,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 7, 15);
INSERT INTO public.form_param_values VALUES (14, 93, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss]
ppi = (1 - [saa_cw_no_4] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_no_4,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 10, 16);
INSERT INTO public.form_param_values VALUES (14, 94, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_200], [saa_loss]
ppi = (1 - [saa_cw_no_40] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_no_40,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 13, 17);
INSERT INTO public.form_param_values VALUES (14, 90, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_pan] - [saa_cw_no_200]', 'saa_cw_no_200,saa_cw_pan', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 18, 13);
INSERT INTO public.form_param_values VALUES (14, 95, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_loss]
ppi = (1 - [saa_cw_no_200] / [saa_M_initial]) * 100;
ROUND(ppi, 1)', 'saa_cw_no_200,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 16, 18);
INSERT INTO public.form_param_values VALUES (13, 66, 0, false, NULL, '', 'grp1', true, '[value] >= 45.0', '>= 45.0', false, NULL, 1, 7);
INSERT INTO public.form_param_values VALUES (21, 115, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 5);
INSERT INTO public.form_param_values VALUES (21, 116, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (21, 114, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [std_M_FAS], [fas_s], [env_temp], [env_rh]
rsd = ([fas_s] / [std_M_FAS]) * 100;
ROUND(rsd, 2)', 'fas_s,std_M_FAS', NULL, true, '[value] <= 0.5', '<= 0.5', false, NULL, 10, 12);
INSERT INTO public.form_param_values VALUES (14, 85, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_1_inch]', 'saa_cw_1_inch', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 3, 8);
INSERT INTO public.form_param_values VALUES (14, 89, 0, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_3_4_inch], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_200] - [saa_cw_no_40]', 'saa_cw_no_200,saa_cw_no_40', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 15, 12);
INSERT INTO public.form_param_values VALUES (15, 110, 0, true, '// [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
MW_K2Cr2O7 = 294.185; // g/mol
V_flask = 0.25000; // L
m = [fas_nm_K2Cr2O7] / (MW_K2Cr2O7 * V_flask);
ROUND(m, 6)', 'fas_nm_K2Cr2O7', NULL, false, NULL, NULL, false, NULL, 6, 6);
INSERT INTO public.form_param_values VALUES (15, 111, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
M_i = (6 * [fas_M_K2Cr2O7] * [[fas_V_K2Cr2O7]]) / [[fas_V]];
ROUND(M_i, 6)', 'fas_M_K2Cr2O7,fas_V,fas_V_K2Cr2O7', NULL, false, NULL, NULL, false, NULL, 7, 7);
INSERT INTO public.form_param_values VALUES (15, 109, 0, true, '// [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
[[fas_V_K2Cr2O7_final]] - [[fas_V_K2Cr2O7_initial]]', 'fas_V_K2Cr2O7_final,fas_V_K2Cr2O7_initial', NULL, false, NULL, NULL, false, NULL, 4, 4);
INSERT INTO public.form_param_values VALUES (15, 115, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 5);
INSERT INTO public.form_param_values VALUES (15, 116, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (15, 107, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (15, 108, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 3, 3);
INSERT INTO public.form_param_values VALUES (15, 112, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_s], [fas_rsd], [env_temp], [env_rh]
AVG([[fas_M_i]])', 'fas_M_i', NULL, false, NULL, NULL, false, NULL, 8, 8);
INSERT INTO public.form_param_values VALUES (15, 113, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_rsd], [env_temp], [env_rh]
sdm = ([[fas_M_i]] - [fas_M])^2;
n = COUNT([[fas_M_i]]);
s = SQRT(SUM(sdm) / (n - 1));
ROUND(s, 8)
', 'fas_M,fas_M_i', NULL, false, NULL, NULL, false, NULL, 9, 10);
INSERT INTO public.form_param_values VALUES (15, 114, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [env_temp], [env_rh]
rsd = ([fas_s] / [fas_M]) * 100;
ROUND(rsd, 2)', 'fas_M,fas_s', NULL, true, '[value] <= 0.5', '<= 0.5', false, NULL, 10, 11);
INSERT INTO public.form_param_values VALUES (15, 102, 0, false, NULL, '', NULL, true, '[value] >= 20.0 && [value] <= 25.0', '>= 20.0 and <= 25.0', true, NULL, 12, 12);
INSERT INTO public.form_param_values VALUES (15, 103, 0, false, NULL, '', NULL, true, '[value] >= 30.0 && [value] <= 65.0', '>= 30.0 and <= 65.0', true, NULL, 13, 13);
INSERT INTO public.form_param_values VALUES (15, 117, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
COUNT([[fas_M_i]])', 'fas_M_i', NULL, true, '[value] >= 3', '>= 3', false, NULL, 11, 9);
INSERT INTO public.form_param_values VALUES (16, 121, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 8, 4);
INSERT INTO public.form_param_values VALUES (16, 122, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 9, 5);
INSERT INTO public.form_param_values VALUES (16, 123, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 10, 6);
INSERT INTO public.form_param_values VALUES (16, 126, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_N_grav], [dcr_n], [dcr_Bias], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
m_net = [dcr_m2] - [dcr_m1];
MW_K2Cr2O7 = 294.185; // g/mol
M_grav = m_net / (MW_K2Cr2O7 * [dcr_V_flask]);
ROUND(M_grav, 7)', 'dcr_m1,dcr_m2,dcr_V_flask', NULL, false, NULL, NULL, false, NULL, 4, 10);
INSERT INTO public.form_param_values VALUES (16, 127, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_n], [dcr_Bias], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
N_grav = 6 * [dcr_M_grav];
ROUND(N_grav, 6)
', 'dcr_M_grav', NULL, false, NULL, NULL, false, NULL, 5, 11);
INSERT INTO public.form_param_values VALUES (16, 102, 0, false, NULL, '', NULL, true, '[value] >= 17.0 && [value] <= 23.0', '>= 17.0 and <= 23.0', false, NULL, 20, 20);
INSERT INTO public.form_param_values VALUES (16, 103, 0, false, NULL, '', NULL, true, '[value] >= 30.0 && [value] <= 60.0', '>= 30.0 and <= 60.0', false, NULL, 21, 21);
INSERT INTO public.form_param_values VALUES (16, 129, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_M_titr], [dcr_N_titr], [dcr_Bias], [dcr_M_cert], [dcr_N_cert], [dcr_n], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
sdm = ([[dcr_V_FAS_i]] - [dcr_V_FAS])^2;
s = SQRT(SUM(sdm) / ([dcr_n] - 1));
s', 'dcr_n,dcr_V_FAS,dcr_V_FAS_i', NULL, false, NULL, NULL, false, NULL, 17, 18);
INSERT INTO public.form_param_values VALUES (16, 130, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_Bias], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
COUNT([[dcr_V_FAS_i]])', 'dcr_V_FAS_i', NULL, true, '[value] >= 3', '>= 3', false, NULL, 16, 17);
INSERT INTO public.form_param_values VALUES (16, 124, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 11, 7);
INSERT INTO public.form_param_values VALUES (16, 118, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (16, 119, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (16, 120, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 3);
INSERT INTO public.form_param_values VALUES (16, 125, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_n], [dcr_Bias], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
[[dcr_V_final]] - [[dcr_V_init]]', 'dcr_V_final,dcr_V_init', NULL, false, NULL, NULL, false, NULL, 12, 8);
INSERT INTO public.form_param_values VALUES (16, 128, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_M_titr], [dcr_N_titr], [dcr_M_cert], [dcr_N_cert], [dcr_n], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
bias = IF([dcr_M_titr] >= [dcr_M_grav], [dcr_M_titr] - [dcr_M_grav], [dcr_M_grav] - [dcr_M_titr]) / [dcr_M_grav];
bias = bias * 100;
ROUND(bias, 4)', 'dcr_M_grav,dcr_M_titr', NULL, true, '[value] <= 0.5', '<= 0.5', false, NULL, 15, 14);
INSERT INTO public.form_param_values VALUES (26, 50, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 6, 11);
INSERT INTO public.form_param_values VALUES (16, 131, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_M_titr], [dcr_N_titr], [dcr_Bias], [dcr_M_cert], [dcr_N_cert], [dcr_n], [dcr_s], [env_temp], [env_rh], [env_airvel]
rsd = [dcr_s] / [dcr_V_FAS] * 100;
rsd', 'dcr_s,dcr_V_FAS', NULL, true, '[value] <= 0.5', '<= 0.5', false, NULL, 18, 19);
INSERT INTO public.form_param_values VALUES (16, 132, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_M_grav], [dcr_N_grav], [dcr_n], [dcr_Bias], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
AVG([[dcr_V_FAS_i]])', 'dcr_V_FAS_i', NULL, false, NULL, NULL, false, NULL, 13, 9);
INSERT INTO public.form_param_values VALUES (16, 133, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_N_titr], [dcr_Bias], [dcr_M_cert], [dcr_N_cert], [dcr_n], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
M_titr = [dcr_M_FAS] * [dcr_V_FAS] / (6 * [dcr_V_dig]);
M_titr', 'dcr_M_FAS,dcr_V_dig,dcr_V_FAS', NULL, false, NULL, NULL, false, NULL, 14, 12);
INSERT INTO public.form_param_values VALUES (16, 135, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_M_titr], [dcr_N_titr], [dcr_Bias], [dcr_N_cert], [dcr_n], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
ROUND([dcr_M_grav], 4)', 'dcr_M_grav', NULL, false, NULL, NULL, false, NULL, 7, 15);
INSERT INTO public.form_param_values VALUES (16, 136, 0, true, '// [dcr_m1], [dcr_m2], [dcr_V_flask], [dcr_M_FAS], [dcr_V_dig], [[dcr_V_init]], [[dcr_V_final]], [[dcr_V_FAS_i]], [dcr_V_FAS], [dcr_M_grav], [dcr_N_grav], [dcr_M_titr], [dcr_N_titr], [dcr_Bias], [dcr_M_cert], [dcr_n], [dcr_s], [dcr_RSD], [env_temp], [env_rh], [env_airvel]
ROUND([dcr_N_grav], 4)', 'dcr_N_grav', NULL, false, NULL, NULL, false, NULL, 6, 16);
INSERT INTO public.form_param_values VALUES (17, 140, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 4);
INSERT INTO public.form_param_values VALUES (16, 104, 0, false, NULL, '', NULL, true, '[value] >= 0.4 && [value] <= 0.6', '>= 0.4 and <= 0.6', false, NULL, 22, 22);
INSERT INTO public.form_param_values VALUES (17, 141, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 5);
INSERT INTO public.form_param_values VALUES (17, 105, 0, true, '// [cod_V_sample], [cod_V_B], [cod_V_S], [cod_V_STD], [cod_M_FAS], [cod_recovery], [env_temp], [env_rh], [env_airvel]
cod = ([cod_V_B] - [cod_V_S]) * [cod_M_FAS] * 8000 / [cod_V_sample];
ROUND(cod, 1)', 'cod_M_FAS,cod_V_B,cod_V_S,cod_V_sample', NULL, false, NULL, NULL, false, NULL, 6, 6);
INSERT INTO public.form_param_values VALUES (17, 102, 0, false, NULL, '', NULL, true, '[value] >= 17.0 && [value] <= 23.0', '>= 17.0 and <= 23.0', false, NULL, 8, 8);
INSERT INTO public.form_param_values VALUES (17, 143, 0, true, '// [cod_V_sample], [cod_V_B], [cod_V_S], [cod_V_STD], [cod_M_FAS], [cod], [env_temp], [env_rh], [env_airvel]
cod_target = 500; // mg/L O2
cod_measured = ([cod_V_B] - [cod_V_STD]) * [cod_M_FAS] * 8000 / [cod_V_sample];
recovery = (cod_measured / cod_target) * 100;
recovery', 'cod_M_FAS,cod_V_B,cod_V_sample,cod_V_STD', NULL, true, '[value] >= 95.0 && [value] <= 105.0', '>= 95.0 and <= 105.0', false, NULL, 7, 7);
INSERT INTO public.form_param_values VALUES (17, 103, 0, false, NULL, '', NULL, true, '[value] >= 40.0 && [value] <= 65.0', '>= 40.0 and <= 65.0', false, NULL, 9, 9);
INSERT INTO public.form_param_values VALUES (17, 104, 0, false, NULL, '', NULL, true, '[value] >= 0.40 && [value] <= 0.60', '>= 0.40 and <= 0.60', false, NULL, 10, 10);
INSERT INTO public.form_param_values VALUES (17, 137, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (17, 138, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (17, 139, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 3);
INSERT INTO public.form_param_values VALUES (18, 46, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (18, 47, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (18, 48, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 5);
INSERT INTO public.form_param_values VALUES (18, 49, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 6);
INSERT INTO public.form_param_values VALUES (18, 50, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (18, 51, 0, true, '// [mco_d1], [mco_d2], [mco_h1], [mco_h2], [mco_P]
pi = 3.141592653589793;
d = ([mco_d1] + [mco_d2]) / 2;
// h = ([mco_h1] + [mco_h2]) / 2;
A = pi * (d / 2)^2;
sigma = ([mco_P] * 1000) / A;
ROUND(sigma, 1)', 'mco_d1,mco_d2,mco_P', '', false, NULL, NULL, false, NULL, 7, 1);
INSERT INTO public.form_param_values VALUES (18, 52, 0, true, '// [mco_d1], [mco_d2], [mco_h1], [mco_h2], [mco_P], [mco_sigma]
d = ([mco_d1] + [mco_d2]) / 2;
h = ([mco_h1] + [mco_h2]) / 2;
R = h / d;
ROUND(R, 1)', 'mco_d1,mco_d2,mco_h1,mco_h2', NULL, true, '[value] >= 1.75 && [value] <= 2.10', '>= 1.75 and <= 2.10', false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (19, 53, 0, false, '', '', 'col1', false, NULL, NULL, false, NULL, 1, 5);
INSERT INTO public.form_param_values VALUES (19, 54, 0, false, '', '', 'col1', false, NULL, NULL, false, NULL, 2, 6);
INSERT INTO public.form_param_values VALUES (19, 55, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_RSD], [tss_n]
tss = AVG([[tss_Xi]]);
IF(tss >= 10, ROUND(tss), ROUND(tss, 1))', 'tss_Xi', '', false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (19, 58, 0, true, '// [[tss_V]], [[tss_W]], [tss_X], [tss_RSD], [tss_n]
[[tss_W]] / [[tss_V]]', 'tss_V,tss_W', '', false, NULL, NULL, false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (19, 56, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_X], [tss_n]
// Squared deviations from the mean
sdm = ([[tss_Xi]] - [tss_X])^2;
//Sample Standard Deviation
s = SQRT(SUM(sdm) / ([tss_n] - 1));
rsd = (s / [tss_X]) * 100;
ROUND(rsd, 2)', 'tss_n,tss_X,tss_Xi', NULL, true, '[value] <= 5.0', '<= 5.0', false, NULL, 6, 2);
INSERT INTO public.form_param_values VALUES (19, 57, 0, true, '// [[tss_V]], [[tss_W]], [[tss_Xi]], [tss_X], [tss_RSD]
COUNT([[tss_Xi]])', 'tss_Xi', NULL, true, '[value] >= 3 && [value] <= 20', '>= 3 and <= 20', false, NULL, 5, 3);
INSERT INTO public.form_param_values VALUES (20, 59, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 1, 5);
INSERT INTO public.form_param_values VALUES (20, 60, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 2, 6);
INSERT INTO public.form_param_values VALUES (20, 61, 0, false, '', '', 'grp1', false, NULL, NULL, false, NULL, 3, 7);
INSERT INTO public.form_param_values VALUES (20, 62, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [lod_X], [lod_s], [lod_n]
sm = (([[lod_m1]] - [[lod_m2]]) / ([[lod_m1]] - [[lod_m0]])) * 100;
ROUND(sm, 2)', 'lod_m0,lod_m1,lod_m2', '', false, NULL, NULL, false, NULL, 4, 1);
INSERT INTO public.form_param_values VALUES (20, 63, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_s], [lod_n]
mm = AVG([[lod_i]]);
ROUND(mm, 2)', 'lod_i', '', false, NULL, NULL, false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (20, 64, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_X], [lod_n]
sdm = ([[lod_i]] - [lod_X])^2;
s = SQRT(SUM(sdm) / ([lod_n] - 1));
ROUND(s, 3)', 'lod_i,lod_n,lod_X', '', false, NULL, NULL, false, NULL, 7, 3);
INSERT INTO public.form_param_values VALUES (20, 65, 0, true, '// [[lod_m0]], [[lod_m1]], [[lod_m2]], [[lod_i]], [lod_X], [lod_s]
COUNT([[lod_i]])', 'lod_i', NULL, true, '[value] >= 3 && [value] <= 5', '>= 3 and <= 5', false, NULL, 6, 4);
INSERT INTO public.form_param_values VALUES (21, 107, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (21, 108, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 3, 3);
INSERT INTO public.form_param_values VALUES (21, 109, 0, true, '// [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
[[fas_V_K2Cr2O7_final]] - [[fas_V_K2Cr2O7_initial]]', 'fas_V_K2Cr2O7_final,fas_V_K2Cr2O7_initial', NULL, false, NULL, NULL, false, NULL, 4, 4);
INSERT INTO public.form_param_values VALUES (21, 110, 0, true, '// [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
MW_K2Cr2O7 = 294.185; // g/mol
V_flask = 0.25000; // L
m = [fas_nm_K2Cr2O7] / (MW_K2Cr2O7 * V_flask);
ROUND(m, 6)', 'fas_nm_K2Cr2O7', NULL, false, NULL, NULL, false, NULL, 6, 6);
INSERT INTO public.form_param_values VALUES (21, 111, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
M_i = (6 * [fas_M_K2Cr2O7] * [[fas_V_K2Cr2O7]]) / [[fas_V]];
ROUND(M_i, 6)', 'fas_M_K2Cr2O7,fas_V,fas_V_K2Cr2O7', NULL, false, NULL, NULL, false, NULL, 7, 7);
INSERT INTO public.form_param_values VALUES (21, 113, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [std_M_FAS], [fas_rsd], [env_temp], [env_rh]
sdm = ([[fas_M_i]] - [std_M_FAS])^2;
n = COUNT([[fas_M_i]]);
s = SQRT(SUM(sdm) / (n - 1));
ROUND(s, 8)
', 'fas_M_i,std_M_FAS', NULL, false, NULL, NULL, false, NULL, 9, 11);
INSERT INTO public.form_param_values VALUES (21, 117, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_s], [fas_rsd], [env_temp], [env_rh]
COUNT([[fas_M_i]])', 'fas_M_i', NULL, true, '[value] >= 3', '>= 3', false, NULL, 11, 10);
INSERT INTO public.form_param_values VALUES (21, 102, 0, false, NULL, '', NULL, true, '[value] >= 20.0 && [value] <= 25.0', '>= 20.0 and <= 25.0', true, NULL, 12, 13);
INSERT INTO public.form_param_values VALUES (21, 103, 0, false, NULL, '', NULL, true, '[value] >= 30.0 && [value] <= 65.0', '>= 30.0 and <= 65.0', true, NULL, 13, 14);
INSERT INTO public.form_param_values VALUES (22, 137, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (22, 138, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 2);
INSERT INTO public.form_param_values VALUES (22, 139, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 3);
INSERT INTO public.form_param_values VALUES (22, 102, 0, false, NULL, '', NULL, true, '[value] >= 17.0 && [value] <= 23.0', '>= 17.0 and <= 23.0', false, NULL, 8, 9);
INSERT INTO public.form_param_values VALUES (21, 149, 0, true, '// [[fas_V_K2Cr2O7]], [[fas_V_K2Cr2O7_initial]], [[fas_V_K2Cr2O7_final]], [[fas_V]], [fas_nm_K2Cr2O7], [fas_M_K2Cr2O7], [[fas_M_i]], [fas_M], [fas_n], [fas_s], [fas_rsd], [env_temp], [env_rh]
AVG([[fas_M_i]])
', 'fas_M_i', NULL, false, NULL, NULL, false, NULL, 8, 9);
INSERT INTO public.form_param_values VALUES (22, 103, 0, false, NULL, '', NULL, true, '[value] >= 40.0 && [value] <= 65.0', '>= 40.0 and <= 65.0', false, NULL, 9, 10);
INSERT INTO public.form_param_values VALUES (22, 140, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 4);
INSERT INTO public.form_param_values VALUES (22, 104, 0, false, NULL, '', NULL, true, '[value] >= 0.40 && [value] <= 0.60', '>= 0.40 and <= 0.60', false, NULL, 10, 11);
INSERT INTO public.form_param_values VALUES (22, 105, 0, true, '// [cod_V_sample], [cod_V_B], [cod_V_S], [cod_V_STD], [std_M_FAS], [cod_recovery], [env_temp], [env_rh], [env_airvel]
cod = ([cod_V_B] - [cod_V_S]) * [std_M_FAS] * 8000 / [cod_V_sample];
ROUND(cod, 1)', 'cod_V_B,cod_V_S,cod_V_sample,std_M_FAS', NULL, false, NULL, NULL, false, NULL, 6, 7);
INSERT INTO public.form_param_values VALUES (22, 143, 0, true, '// [cod_V_sample], [cod_V_B], [cod_V_S], [cod_V_STD], [std_M_FAS], [cod], [env_temp], [env_rh], [env_airvel]
cod_target = 500; // mg/L O2
cod_measured = ([cod_V_B] - [cod_V_STD]) * [std_M_FAS] * 8000 / [cod_V_sample];
recovery = (cod_measured / cod_target) * 100;
recovery', 'cod_V_B,cod_V_sample,cod_V_STD,std_M_FAS', NULL, true, '[value] >= 95.0 && [value] <= 105.0', '>= 95.0 and <= 105.0', false, NULL, 7, 8);
INSERT INTO public.form_param_values VALUES (22, 149, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 6);
INSERT INTO public.form_param_values VALUES (24, 153, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 4);
INSERT INTO public.form_param_values VALUES (24, 154, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 5);
INSERT INTO public.form_param_values VALUES (25, 163, 0, true, '// [std_N_thiosulfate], [ths_RSD], [ths_n], [ths_V_std], [cert_sol_KIO3], [[ths_V_i]], [[ths_V_f]], [env_temp], [env_rh]
[[ths_V_f]] - [[ths_V_i]]', 'ths_V_f,ths_V_i', NULL, false, NULL, NULL, false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (24, 156, 0, true, '// [wdo_DO], [wdo_V_s], [wdo_B_i], [wdo_B_f], [std_N_thiosulfate]
V_titrant = [wdo_B_f] - [wdo_B_i];
V_titrant', 'wdo_B_f,wdo_B_i', NULL, false, NULL, NULL, false, NULL, 3, 2);
INSERT INTO public.form_param_values VALUES (25, 161, 0, true, '// [std_N_thiosulfate], [ths_n], [ths_V_std], [cert_sol_KIO3], [[ths_V_i]], [[ths_V_f]], [[ths_V_t]]
V_avg = AVG([[ths_V_t]]);
dev = ([[ths_V_t]] - V_avg)^2;
s = SQRT(SUM(dev) / ([ths_n] - 1));
RSD = (s / V_avg) * 100;
ROUND(RSD, 2)', 'ths_n,ths_V_t', NULL, true, '[value] <= 0.50', '<= 0.50', false, NULL, 8, 3);
INSERT INTO public.form_param_values VALUES (25, 102, 0, false, NULL, '', NULL, true, '[value] >= 20.0 && [value] <= 25.0', '>= 20.0 and <= 25.0', false, NULL, 9, 9);
INSERT INTO public.form_param_values VALUES (25, 150, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 6);
INSERT INTO public.form_param_values VALUES (23, 157, 0, true, '// [wdo_V_s], [wdo_B_i], [wdo_B_f], [std_N_thiosulfate], [wdo_V_b]
V_titrant = [wdo_B_f] - [wdo_B_i];
V_net = V_titrant - [wdo_V_b];
DO = (V_net * [std_N_thiosulfate] * 8000) / [wdo_V_s];
ROUND(DO, 2)', 'std_N_thiosulfate,wdo_B_f,wdo_B_i,wdo_V_b,wdo_V_s', NULL, false, NULL, NULL, false, NULL, 6, 1);
INSERT INTO public.form_param_values VALUES (23, 152, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 2);
INSERT INTO public.form_param_values VALUES (23, 153, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (23, 154, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 4);
INSERT INTO public.form_param_values VALUES (23, 155, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 5);
INSERT INTO public.form_param_values VALUES (23, 156, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 6);
INSERT INTO public.form_param_values VALUES (25, 158, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 5);
INSERT INTO public.form_param_values VALUES (25, 159, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 3, 7);
INSERT INTO public.form_param_values VALUES (25, 103, 0, false, NULL, '', NULL, true, '[value] <= 60.0', '<= 60.0', false, NULL, 10, 10);
INSERT INTO public.form_param_values VALUES (25, 160, 0, false, NULL, '', 'grp1', false, NULL, NULL, false, NULL, 4, 8);
INSERT INTO public.form_param_values VALUES (25, 162, 0, true, '// [std_N_thiosulfate], [ths_RSD], [ths_V_std], [cert_sol_KIO3], [[ths_V_i]], [[ths_V_f]], [[ths_V_t]]
COUNT([[ths_V_t]])', 'ths_V_t', NULL, true, '[value] >= 3', '>= 3', false, NULL, 7, 4);
INSERT INTO public.form_param_values VALUES (25, 155, 0, true, '// [ths_RSD], [ths_n], [ths_V_std], [cert_sol_KIO3], [[ths_V_i]], [[ths_V_f]], [[ths_V_t]]
V_avg = AVG([[ths_V_t]]);
N_thiosulfate = ([ths_V_std] * [cert_sol_KIO3]) / V_avg;
ROUND(N_thiosulfate, 4)', 'cert_sol_KIO3,ths_V_std,ths_V_t', NULL, false, NULL, NULL, false, NULL, 6, 1);
INSERT INTO public.form_param_values VALUES (8, 28, 0, true, '// [[test_j]], [test_k], [pga], [[pgb]], [[pgd]], [pgc]
tg = AVG([[pgb]]);
ROUND(tg, 2)', 'pgb', NULL, false, NULL, NULL, false, NULL, 9, 1);
INSERT INTO public.form_param_values VALUES (8, 37, 0, true, '// [test_g], [test_k], [pga], [[pgb]], [[pgd]], [pgc], [[pge]], [[pgf]]
tj = [[pgb]] * [pga] + [[pgd]] * [pgc] + [[pge]] + [[pgf]];
ROUND(tj, 2)', 'pga,pgb,pgc,pgd,pge,pgf', NULL, false, NULL, NULL, false, NULL, 13, 3);
INSERT INTO public.form_param_values VALUES (8, 43, 0, true, '// [test_g], [test_h], [[test_j]], [test_k], [tlb], [pga], [pgc], [[pgb]], [[pgd]], [[pge]], [[pgf]]
IF([[pgf]],0,1) // equivalent for NOT', 'pgf', NULL, true, '[value] == 0', '== No', false, NULL, 14, 6);
INSERT INTO public.form_param_values VALUES (26, 170, 1, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 4);
INSERT INTO public.form_param_values VALUES (26, 170, 2, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 3, 5);
INSERT INTO public.form_param_values VALUES (26, 170, 3, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 4, 6);
INSERT INTO public.form_param_values VALUES (26, 170, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 1, 3);
INSERT INTO public.form_param_values VALUES (26, 51, 0, true, '// [mco_sz_d1], [mco_sz_d2], [mco_sz_h1], [mco_sz_h2], [mco_P]
pi = 3.141592653589793;
d = ([mco_sz_d1] + [mco_sz_d2]) / 2;
// h = ([mco_sz_h1] + [mco_sz_h2]) / 2;
A = pi * (d / 2)^2;
sigma = ([mco_P] * 1000) / A;
ROUND(sigma, 1)', 'mco_P,mco_sz_d1,mco_sz_d2', NULL, false, NULL, NULL, false, NULL, 7, 1);
INSERT INTO public.form_param_values VALUES (27, 78, 0, false, NULL, '', NULL, true, '[value] >= 5000.0', '>= 5000.0', false, NULL, 1, 1);
INSERT INTO public.form_param_values VALUES (26, 52, 0, true, '// [mco_sz_d1], [mco_sz_d2], [mco_sz_h1], [mco_sz_h2], [mco_P], [mco_sigma]
d = ([mco_sz_d1] + [mco_sz_d2]) / 2;
h = ([mco_sz_h1] + [mco_sz_h2]) / 2;
R = h / d;
ROUND(R, 1)', 'mco_sz_d1,mco_sz_d2,mco_sz_h1,mco_sz_h2', NULL, true, '[value] >= 1.75 && [value] <= 2.10', '>= 1.75 and <= 2.10', false, NULL, 5, 2);
INSERT INTO public.form_param_values VALUES (27, 171, 1, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 5, 5);
INSERT INTO public.form_param_values VALUES (27, 171, 2, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 8, 6);
INSERT INTO public.form_param_values VALUES (27, 171, 3, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 11, 7);
INSERT INTO public.form_param_values VALUES (27, 171, 4, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 14, 8);
INSERT INTO public.form_param_values VALUES (27, 171, 5, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 17, 9);
INSERT INTO public.form_param_values VALUES (27, 171, 0, false, NULL, '', NULL, false, NULL, NULL, false, NULL, 2, 3);
INSERT INTO public.form_param_values VALUES (27, 172, 0, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_inch_1]', 'saa_cw_inch_1', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 3, 10);
INSERT INTO public.form_param_values VALUES (27, 172, 1, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_inch_3_4] - [saa_cw_inch_1]', 'saa_cw_inch_1,saa_cw_inch_3_4', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 6, 11);
INSERT INTO public.form_param_values VALUES (27, 172, 2, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_4] - [saa_cw_inch_3_4]', 'saa_cw_inch_3_4,saa_cw_no_4', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 9, 12);
INSERT INTO public.form_param_values VALUES (27, 173, 0, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
ppi = (1 - [saa_cw_inch_1] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_inch_1,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 4, 16);
INSERT INTO public.form_param_values VALUES (27, 173, 1, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
ppi = (1 - [saa_cw_inch_3_4] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_inch_3_4,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 7, 17);
INSERT INTO public.form_param_values VALUES (27, 173, 2, true, '// [saa_M_initial], [saa_cw_1_inch], [saa_cw_3_4_inch], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_1_inch], [saa_Mi_3_4_inch], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_1_inch], [saa_PPi_3_4_inch], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss]
ppi = (1 - [saa_cw_no_4] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_no_4,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 10, 18);
INSERT INTO public.form_param_values VALUES (27, 172, 3, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_40] - [saa_cw_no_4]', 'saa_cw_no_4,saa_cw_no_40', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 12, 13);
INSERT INTO public.form_param_values VALUES (27, 172, 4, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_no_200] - [saa_cw_no_40]', 'saa_cw_no_200,saa_cw_no_40', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 15, 14);
INSERT INTO public.form_param_values VALUES (27, 172, 5, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
[saa_cw_pan] - [saa_cw_no_200]', 'saa_cw_no_200,saa_cw_pan', NULL, true, '[value] >= 0 && [value] <= 2000.0', '>= 0 and <= 2000.0', false, NULL, 18, 15);
INSERT INTO public.form_param_values VALUES (27, 173, 4, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
ppi = (1 - [saa_cw_no_200] / [saa_M_initial]) * 100;
ROUND(ppi, 1)', 'saa_cw_no_200,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 16, 20);
INSERT INTO public.form_param_values VALUES (27, 96, 0, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
loss = (([saa_M_initial] - [saa_cw_pan]) / [saa_M_initial]) * 100;
ROUND(loss, 2)', 'saa_cw_pan,saa_M_initial', NULL, true, '[value] >= 0 && [value] <= 0.30', '>= 0 and <= 0.30', false, NULL, 19, 21);
INSERT INTO public.form_param_values VALUES (27, 173, 3, true, '// [saa_M_initial], [saa_cw_inch_1], [saa_cw_inch_3_4], [saa_cw_no_4], [saa_cw_no_40], [saa_cw_no_200], [saa_cw_pan], [saa_Mi_inch_3_4], [saa_Mi_no_4], [saa_Mi_no_40], [saa_Mi_no_200], [saa_Mi_pan], [saa_PPi_inch_1], [saa_PPi_inch_3_4], [saa_PPi_no_4], [saa_PPi_no_40], [saa_PPi_no_200], [saa_loss], [saa_MV_inch_3_4], [saa_MV_no_4], [saa_MV_no_40], [saa_MV_no_200], [saa_MV_pan]
ppi = (1 - [saa_cw_no_40] / [saa_M_initial]) * 100;
ROUND(ppi)', 'saa_cw_no_40,saa_M_initial', NULL, false, NULL, NULL, false, NULL, 13, 19);


--
-- Data for Name: form_params; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_params VALUES (1, 3);
INSERT INTO public.form_params VALUES (1, 6);
INSERT INTO public.form_params VALUES (1, 7);
INSERT INTO public.form_params VALUES (1, 8);
INSERT INTO public.form_params VALUES (1, 9);
INSERT INTO public.form_params VALUES (1, 10);
INSERT INTO public.form_params VALUES (1, 11);
INSERT INTO public.form_params VALUES (2, 1);
INSERT INTO public.form_params VALUES (2, 12);
INSERT INTO public.form_params VALUES (2, 13);
INSERT INTO public.form_params VALUES (2, 14);
INSERT INTO public.form_params VALUES (3, 1);
INSERT INTO public.form_params VALUES (3, 2);
INSERT INTO public.form_params VALUES (3, 3);
INSERT INTO public.form_params VALUES (3, 19);
INSERT INTO public.form_params VALUES (4, 1);
INSERT INTO public.form_params VALUES (4, 21);
INSERT INTO public.form_params VALUES (4, 22);
INSERT INTO public.form_params VALUES (5, 2);
INSERT INTO public.form_params VALUES (5, 24);
INSERT INTO public.form_params VALUES (5, 25);
INSERT INTO public.form_params VALUES (6, 4);
INSERT INTO public.form_params VALUES (6, 27);
INSERT INTO public.form_params VALUES (7, 28);
INSERT INTO public.form_params VALUES (7, 29);
INSERT INTO public.form_params VALUES (7, 30);
INSERT INTO public.form_params VALUES (7, 31);
INSERT INTO public.form_params VALUES (7, 36);
INSERT INTO public.form_params VALUES (7, 37);
INSERT INTO public.form_params VALUES (7, 38);
INSERT INTO public.form_params VALUES (7, 41);
INSERT INTO public.form_params VALUES (8, 28);
INSERT INTO public.form_params VALUES (8, 29);
INSERT INTO public.form_params VALUES (8, 30);
INSERT INTO public.form_params VALUES (8, 31);
INSERT INTO public.form_params VALUES (8, 36);
INSERT INTO public.form_params VALUES (8, 37);
INSERT INTO public.form_params VALUES (8, 38);
INSERT INTO public.form_params VALUES (8, 39);
INSERT INTO public.form_params VALUES (8, 40);
INSERT INTO public.form_params VALUES (8, 41);
INSERT INTO public.form_params VALUES (8, 42);
INSERT INTO public.form_params VALUES (8, 43);
INSERT INTO public.form_params VALUES (8, 44);
INSERT INTO public.form_params VALUES (8, 45);
INSERT INTO public.form_params VALUES (9, 28);
INSERT INTO public.form_params VALUES (9, 29);
INSERT INTO public.form_params VALUES (9, 30);
INSERT INTO public.form_params VALUES (9, 31);
INSERT INTO public.form_params VALUES (9, 36);
INSERT INTO public.form_params VALUES (9, 37);
INSERT INTO public.form_params VALUES (9, 38);
INSERT INTO public.form_params VALUES (10, 46);
INSERT INTO public.form_params VALUES (10, 47);
INSERT INTO public.form_params VALUES (10, 48);
INSERT INTO public.form_params VALUES (10, 49);
INSERT INTO public.form_params VALUES (10, 50);
INSERT INTO public.form_params VALUES (10, 51);
INSERT INTO public.form_params VALUES (10, 52);
INSERT INTO public.form_params VALUES (11, 53);
INSERT INTO public.form_params VALUES (11, 54);
INSERT INTO public.form_params VALUES (11, 55);
INSERT INTO public.form_params VALUES (11, 56);
INSERT INTO public.form_params VALUES (11, 57);
INSERT INTO public.form_params VALUES (11, 58);
INSERT INTO public.form_params VALUES (12, 59);
INSERT INTO public.form_params VALUES (12, 60);
INSERT INTO public.form_params VALUES (12, 61);
INSERT INTO public.form_params VALUES (12, 62);
INSERT INTO public.form_params VALUES (12, 63);
INSERT INTO public.form_params VALUES (12, 64);
INSERT INTO public.form_params VALUES (12, 65);
INSERT INTO public.form_params VALUES (13, 66);
INSERT INTO public.form_params VALUES (13, 67);
INSERT INTO public.form_params VALUES (13, 68);
INSERT INTO public.form_params VALUES (13, 69);
INSERT INTO public.form_params VALUES (13, 72);
INSERT INTO public.form_params VALUES (13, 73);
INSERT INTO public.form_params VALUES (13, 74);
INSERT INTO public.form_params VALUES (13, 75);
INSERT INTO public.form_params VALUES (13, 76);
INSERT INTO public.form_params VALUES (13, 77);
INSERT INTO public.form_params VALUES (14, 78);
INSERT INTO public.form_params VALUES (14, 79);
INSERT INTO public.form_params VALUES (14, 80);
INSERT INTO public.form_params VALUES (14, 81);
INSERT INTO public.form_params VALUES (14, 82);
INSERT INTO public.form_params VALUES (14, 83);
INSERT INTO public.form_params VALUES (14, 84);
INSERT INTO public.form_params VALUES (14, 85);
INSERT INTO public.form_params VALUES (14, 86);
INSERT INTO public.form_params VALUES (14, 87);
INSERT INTO public.form_params VALUES (14, 88);
INSERT INTO public.form_params VALUES (14, 89);
INSERT INTO public.form_params VALUES (14, 90);
INSERT INTO public.form_params VALUES (14, 91);
INSERT INTO public.form_params VALUES (14, 92);
INSERT INTO public.form_params VALUES (14, 93);
INSERT INTO public.form_params VALUES (14, 94);
INSERT INTO public.form_params VALUES (14, 95);
INSERT INTO public.form_params VALUES (14, 96);
INSERT INTO public.form_params VALUES (15, 102);
INSERT INTO public.form_params VALUES (15, 103);
INSERT INTO public.form_params VALUES (15, 107);
INSERT INTO public.form_params VALUES (15, 108);
INSERT INTO public.form_params VALUES (15, 109);
INSERT INTO public.form_params VALUES (15, 110);
INSERT INTO public.form_params VALUES (15, 111);
INSERT INTO public.form_params VALUES (15, 112);
INSERT INTO public.form_params VALUES (15, 113);
INSERT INTO public.form_params VALUES (15, 114);
INSERT INTO public.form_params VALUES (15, 115);
INSERT INTO public.form_params VALUES (15, 116);
INSERT INTO public.form_params VALUES (15, 117);
INSERT INTO public.form_params VALUES (16, 102);
INSERT INTO public.form_params VALUES (16, 103);
INSERT INTO public.form_params VALUES (16, 104);
INSERT INTO public.form_params VALUES (16, 118);
INSERT INTO public.form_params VALUES (16, 119);
INSERT INTO public.form_params VALUES (16, 120);
INSERT INTO public.form_params VALUES (16, 121);
INSERT INTO public.form_params VALUES (16, 122);
INSERT INTO public.form_params VALUES (16, 123);
INSERT INTO public.form_params VALUES (16, 124);
INSERT INTO public.form_params VALUES (16, 125);
INSERT INTO public.form_params VALUES (16, 126);
INSERT INTO public.form_params VALUES (16, 127);
INSERT INTO public.form_params VALUES (16, 128);
INSERT INTO public.form_params VALUES (16, 129);
INSERT INTO public.form_params VALUES (16, 130);
INSERT INTO public.form_params VALUES (16, 131);
INSERT INTO public.form_params VALUES (16, 132);
INSERT INTO public.form_params VALUES (16, 133);
INSERT INTO public.form_params VALUES (16, 135);
INSERT INTO public.form_params VALUES (16, 136);
INSERT INTO public.form_params VALUES (17, 102);
INSERT INTO public.form_params VALUES (17, 103);
INSERT INTO public.form_params VALUES (17, 104);
INSERT INTO public.form_params VALUES (17, 105);
INSERT INTO public.form_params VALUES (17, 137);
INSERT INTO public.form_params VALUES (17, 138);
INSERT INTO public.form_params VALUES (17, 139);
INSERT INTO public.form_params VALUES (17, 140);
INSERT INTO public.form_params VALUES (17, 141);
INSERT INTO public.form_params VALUES (17, 143);
INSERT INTO public.form_params VALUES (18, 46);
INSERT INTO public.form_params VALUES (18, 47);
INSERT INTO public.form_params VALUES (18, 48);
INSERT INTO public.form_params VALUES (18, 49);
INSERT INTO public.form_params VALUES (18, 50);
INSERT INTO public.form_params VALUES (18, 51);
INSERT INTO public.form_params VALUES (18, 52);
INSERT INTO public.form_params VALUES (19, 53);
INSERT INTO public.form_params VALUES (19, 54);
INSERT INTO public.form_params VALUES (19, 55);
INSERT INTO public.form_params VALUES (19, 56);
INSERT INTO public.form_params VALUES (19, 57);
INSERT INTO public.form_params VALUES (19, 58);
INSERT INTO public.form_params VALUES (20, 59);
INSERT INTO public.form_params VALUES (20, 60);
INSERT INTO public.form_params VALUES (20, 61);
INSERT INTO public.form_params VALUES (20, 62);
INSERT INTO public.form_params VALUES (20, 63);
INSERT INTO public.form_params VALUES (20, 64);
INSERT INTO public.form_params VALUES (20, 65);
INSERT INTO public.form_params VALUES (21, 102);
INSERT INTO public.form_params VALUES (21, 103);
INSERT INTO public.form_params VALUES (21, 107);
INSERT INTO public.form_params VALUES (21, 108);
INSERT INTO public.form_params VALUES (21, 109);
INSERT INTO public.form_params VALUES (21, 110);
INSERT INTO public.form_params VALUES (21, 111);
INSERT INTO public.form_params VALUES (21, 113);
INSERT INTO public.form_params VALUES (21, 114);
INSERT INTO public.form_params VALUES (21, 115);
INSERT INTO public.form_params VALUES (21, 116);
INSERT INTO public.form_params VALUES (21, 117);
INSERT INTO public.form_params VALUES (21, 149);
INSERT INTO public.form_params VALUES (22, 102);
INSERT INTO public.form_params VALUES (22, 103);
INSERT INTO public.form_params VALUES (22, 104);
INSERT INTO public.form_params VALUES (22, 105);
INSERT INTO public.form_params VALUES (22, 137);
INSERT INTO public.form_params VALUES (22, 138);
INSERT INTO public.form_params VALUES (22, 139);
INSERT INTO public.form_params VALUES (22, 140);
INSERT INTO public.form_params VALUES (22, 143);
INSERT INTO public.form_params VALUES (22, 149);
INSERT INTO public.form_params VALUES (23, 152);
INSERT INTO public.form_params VALUES (23, 153);
INSERT INTO public.form_params VALUES (23, 154);
INSERT INTO public.form_params VALUES (23, 155);
INSERT INTO public.form_params VALUES (23, 156);
INSERT INTO public.form_params VALUES (23, 157);
INSERT INTO public.form_params VALUES (24, 153);
INSERT INTO public.form_params VALUES (24, 154);
INSERT INTO public.form_params VALUES (24, 156);
INSERT INTO public.form_params VALUES (25, 102);
INSERT INTO public.form_params VALUES (25, 103);
INSERT INTO public.form_params VALUES (25, 150);
INSERT INTO public.form_params VALUES (25, 155);
INSERT INTO public.form_params VALUES (25, 158);
INSERT INTO public.form_params VALUES (25, 159);
INSERT INTO public.form_params VALUES (25, 160);
INSERT INTO public.form_params VALUES (25, 161);
INSERT INTO public.form_params VALUES (25, 162);
INSERT INTO public.form_params VALUES (25, 163);
INSERT INTO public.form_params VALUES (26, 50);
INSERT INTO public.form_params VALUES (26, 51);
INSERT INTO public.form_params VALUES (26, 52);
INSERT INTO public.form_params VALUES (26, 170);
INSERT INTO public.form_params VALUES (27, 78);
INSERT INTO public.form_params VALUES (27, 96);
INSERT INTO public.form_params VALUES (27, 172);
INSERT INTO public.form_params VALUES (27, 171);
INSERT INTO public.form_params VALUES (27, 173);


--
-- Data for Name: forms; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (9, 8, 'v2', 10, false, NULL, false, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (1, 1, 'v0', 10, true, 'TestingFormA', true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 16:41:53.493203+02', 'Qui quis eum blanditiis accusantium accusamus.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (2, 2, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 16:43:14.869321+02', 'Sequi veritatis distinctio delectus atque nesciunt fugit.
Aliquam placeat iste qui unde eaque.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (3, 3, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 16:47:43.20068+02', '- Atque quisquam inventore labore a eaque
- Consectetur consectetur incidunt deleniti mollitia sint', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (4, 4, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 17:00:21.39342+02', '- Accusamus quas id asperiores placeat voluptatem
- Atque ex facilis non magni error quis', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (5, 5, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 17:46:34.396668+02', '- Assumenda eligendi illum voluptatum perspiciatis vel
- Harum soluta nihil excepturi
- Vero quidem alias tempora', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (6, 6, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 17:48:50.759892+02', '- Itaque veniam consequuntur ipsa 
- Saepe error vel voluptas laborum dolore
- Nesciunt sed quibusdam molestiae non ', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (7, 8, 'v0', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-01-08 18:03:04.415193+02', 'Occaecati iusto explicabo excepturi beatae quibusdam', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (10, 9, 'Rev. 3', 10, false, NULL, true, 1, '2026-07-06 04:48:51.328592+03', NULL, true, 1, '2026-07-06 17:47:12.555158+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (11, 10, 'v0', 10, false, NULL, true, 1, '2026-07-07 18:33:55.310236+03', NULL, true, 1, '2026-07-07 19:13:30.471004+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (12, 11, 'v0', 10, false, NULL, true, 1, '2026-07-09 16:17:27.170738+03', NULL, true, 1, '2026-07-09 16:34:18.790669+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (14, 13, 'v0', 10, false, NULL, true, 1, '2026-07-17 20:04:53.080888+03', NULL, true, 1, '2026-07-17 21:57:56.002485+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (13, 12, 'v0', 10, false, NULL, true, 1, '2026-07-11 22:12:27.54704+03', NULL, true, 1, '2026-08-10 14:57:09.819953+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (15, 14, 'v0', 10, false, NULL, true, 1, '2026-09-12 15:48:52.634305+03', NULL, true, 1, '2026-09-14 19:38:36.184043+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (16, 15, 'v0', 10, false, NULL, true, 1, '2026-09-16 17:50:48.157858+03', NULL, true, 1, '2026-09-16 21:23:10.803475+03', 'Consequuntur iusto optio impedit iusto nihil quia', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (17, 16, 'v0', 10, false, NULL, true, 1, '2026-09-17 12:28:09.548804+03', NULL, true, 1, '2026-09-17 12:58:58.028836+03', 'Excepturi beatae quibusdam', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (18, 9, 'Rev. 4', 10, false, '', true, 1, '2026-10-10 12:10:34.57607+03', NULL, true, 1, '2026-10-10 12:21:48.900183+03', 'Consequuntur iusto optio impedit iusto nihil quia', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (19, 10, 'v1', 10, false, '', true, 1, '2026-10-10 12:32:50.213244+03', NULL, true, 1, '2026-10-10 12:39:00.929311+03', 'Consequuntur iusto optio impedit iusto nihil quia', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (20, 11, 'v1', 10, false, '', true, 1, '2026-10-10 13:43:51.368099+03', NULL, true, 1, '2026-10-10 13:49:45.070319+03', 'Sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (21, 14, 'v1', 10, false, '', true, 1, '2026-10-10 14:12:57.235304+03', NULL, true, 1, '2026-10-10 16:10:55.561052+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (22, 16, 'v1', 10, false, '', true, 1, '2026-10-10 16:40:17.658313+03', NULL, true, 1, '2026-10-10 16:46:10.480296+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (23, 17, 'v0', 10, false, NULL, true, 1, '2026-10-14 15:31:29.108971+03', NULL, true, 1, '2026-10-14 15:34:23.500355+03', 'Pellentesque malesuada nulla a mi.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (24, 17, 'v0 Blank', 10, false, '', true, 1, '2026-10-14 15:45:50.989973+03', NULL, true, 1, '2026-10-14 16:46:29.079585+03', 'Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (25, 18, 'v0', 10, false, NULL, true, 1, '2026-10-14 18:09:02.718645+03', NULL, true, 1, '2026-10-14 19:01:17.210402+03', 'Cras non velit nec nisi vulputate nonummy. Maecenas tincidunt lacus at velit.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (8, 8, 'v1', 10, false, NULL, true, 1, '2025-12-13 18:17:42.218999+02', NULL, true, 1, '2026-11-14 13:21:00.670635+02', 'Adsf asdf asdf asdf asdf adsf.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (26, 9, 'Rev. 5', 10, false, '', true, 1, '2026-12-18 16:55:31.639018+02', NULL, true, 1, '2026-12-18 17:52:12.87251+02', 'Pellentesque consectetuer gravida nunc.', false, NULL, NULL, NULL);
INSERT INTO public.forms OVERRIDING SYSTEM VALUE VALUES (27, 13, 'v1', 10, false, '', true, 1, '2026-12-18 18:41:13.69913+02', NULL, true, 1, '2026-12-18 21:57:39.493856+02', 'Quisque diam lorem, interdum vitae, dapibus ac, scelerisque vitae, pede.', false, NULL, NULL, NULL);


--
-- Data for Name: material_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.material_tests VALUES (4, 1);
INSERT INTO public.material_tests VALUES (4, 4);
INSERT INTO public.material_tests VALUES (4, 5);
INSERT INTO public.material_tests VALUES (21, 2);
INSERT INTO public.material_tests VALUES (21, 3);
INSERT INTO public.material_tests VALUES (21, 5);
INSERT INTO public.material_tests VALUES (1, 3);
INSERT INTO public.material_tests VALUES (1, 2);
INSERT INTO public.material_tests VALUES (2, 3);
INSERT INTO public.material_tests VALUES (2, 4);
INSERT INTO public.material_tests VALUES (2, 1);
INSERT INTO public.material_tests VALUES (3, 4);
INSERT INTO public.material_tests VALUES (3, 5);
INSERT INTO public.material_tests VALUES (6, 5);
INSERT INTO public.material_tests VALUES (6, 4);
INSERT INTO public.material_tests VALUES (6, 1);
INSERT INTO public.material_tests VALUES (7, 3);
INSERT INTO public.material_tests VALUES (7, 2);
INSERT INTO public.material_tests VALUES (15, 5);
INSERT INTO public.material_tests VALUES (15, 4);
INSERT INTO public.material_tests VALUES (15, 1);
INSERT INTO public.material_tests VALUES (9, 3);
INSERT INTO public.material_tests VALUES (9, 1);
INSERT INTO public.material_tests VALUES (14, 1);
INSERT INTO public.material_tests VALUES (14, 2);
INSERT INTO public.material_tests VALUES (14, 3);
INSERT INTO public.material_tests VALUES (14, 5);
INSERT INTO public.material_tests VALUES (18, 3);
INSERT INTO public.material_tests VALUES (18, 4);
INSERT INTO public.material_tests VALUES (18, 5);
INSERT INTO public.material_tests VALUES (17, 1);
INSERT INTO public.material_tests VALUES (17, 2);
INSERT INTO public.material_tests VALUES (17, 4);
INSERT INTO public.material_tests VALUES (17, 5);
INSERT INTO public.material_tests VALUES (19, 1);
INSERT INTO public.material_tests VALUES (19, 3);
INSERT INTO public.material_tests VALUES (19, 4);
INSERT INTO public.material_tests VALUES (19, 5);
INSERT INTO public.material_tests VALUES (20, 5);
INSERT INTO public.material_tests VALUES (20, 3);
INSERT INTO public.material_tests VALUES (20, 2);
INSERT INTO public.material_tests VALUES (5, 3);
INSERT INTO public.material_tests VALUES (5, 4);
INSERT INTO public.material_tests VALUES (5, 28);
INSERT INTO public.material_tests VALUES (5, 37);
INSERT INTO public.material_tests VALUES (5, 38);
INSERT INTO public.material_tests VALUES (5, 41);
INSERT INTO public.material_tests VALUES (4, 2);
INSERT INTO public.material_tests VALUES (4, 3);
INSERT INTO public.material_tests VALUES (2, 2);
INSERT INTO public.material_tests VALUES (3, 1);
INSERT INTO public.material_tests VALUES (3, 2);
INSERT INTO public.material_tests VALUES (3, 3);
INSERT INTO public.material_tests VALUES (4, 28);
INSERT INTO public.material_tests VALUES (5, 42);
INSERT INTO public.material_tests VALUES (5, 43);
INSERT INTO public.material_tests VALUES (5, 44);
INSERT INTO public.material_tests VALUES (5, 45);
INSERT INTO public.material_tests VALUES (11, 1);
INSERT INTO public.material_tests VALUES (11, 2);
INSERT INTO public.material_tests VALUES (11, 3);
INSERT INTO public.material_tests VALUES (11, 4);
INSERT INTO public.material_tests VALUES (11, 5);
INSERT INTO public.material_tests VALUES (22, 51);
INSERT INTO public.material_tests VALUES (22, 52);
INSERT INTO public.material_tests VALUES (23, 55);
INSERT INTO public.material_tests VALUES (23, 56);
INSERT INTO public.material_tests VALUES (23, 57);
INSERT INTO public.material_tests VALUES (24, 62);
INSERT INTO public.material_tests VALUES (24, 63);
INSERT INTO public.material_tests VALUES (24, 64);
INSERT INTO public.material_tests VALUES (24, 65);
INSERT INTO public.material_tests VALUES (25, 66);
INSERT INTO public.material_tests VALUES (25, 72);
INSERT INTO public.material_tests VALUES (25, 73);
INSERT INTO public.material_tests VALUES (25, 74);
INSERT INTO public.material_tests VALUES (25, 75);
INSERT INTO public.material_tests VALUES (25, 76);
INSERT INTO public.material_tests VALUES (26, 78);
INSERT INTO public.material_tests VALUES (26, 85);
INSERT INTO public.material_tests VALUES (26, 86);
INSERT INTO public.material_tests VALUES (26, 87);
INSERT INTO public.material_tests VALUES (26, 88);
INSERT INTO public.material_tests VALUES (26, 89);
INSERT INTO public.material_tests VALUES (26, 90);
INSERT INTO public.material_tests VALUES (26, 91);
INSERT INTO public.material_tests VALUES (26, 92);
INSERT INTO public.material_tests VALUES (26, 93);
INSERT INTO public.material_tests VALUES (26, 94);
INSERT INTO public.material_tests VALUES (26, 95);
INSERT INTO public.material_tests VALUES (26, 96);
INSERT INTO public.material_tests VALUES (27, 112);
INSERT INTO public.material_tests VALUES (27, 114);
INSERT INTO public.material_tests VALUES (27, 117);
INSERT INTO public.material_tests VALUES (32, 128);
INSERT INTO public.material_tests VALUES (32, 129);
INSERT INTO public.material_tests VALUES (32, 130);
INSERT INTO public.material_tests VALUES (32, 131);
INSERT INTO public.material_tests VALUES (32, 135);
INSERT INTO public.material_tests VALUES (32, 136);
INSERT INTO public.material_tests VALUES (40, 105);
INSERT INTO public.material_tests VALUES (40, 143);
INSERT INTO public.material_tests VALUES (23, 105);
INSERT INTO public.material_tests VALUES (23, 143);
INSERT INTO public.material_tests VALUES (40, 55);
INSERT INTO public.material_tests VALUES (40, 56);
INSERT INTO public.material_tests VALUES (40, 57);
INSERT INTO public.material_tests VALUES (27, 149);
INSERT INTO public.material_tests VALUES (40, 149);
INSERT INTO public.material_tests VALUES (61, 156);
INSERT INTO public.material_tests VALUES (23, 155);
INSERT INTO public.material_tests VALUES (23, 156);
INSERT INTO public.material_tests VALUES (23, 157);
INSERT INTO public.material_tests VALUES (62, 155);
INSERT INTO public.material_tests VALUES (62, 156);
INSERT INTO public.material_tests VALUES (62, 157);
INSERT INTO public.material_tests VALUES (54, 150);
INSERT INTO public.material_tests VALUES (54, 155);
INSERT INTO public.material_tests VALUES (54, 161);
INSERT INTO public.material_tests VALUES (54, 162);
INSERT INTO public.material_tests VALUES (26, 172);
INSERT INTO public.material_tests VALUES (26, 173);


--
-- Data for Name: materials; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (1, 'Material A', 'MA', 'Description for Material A', 2, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (2, 'Material B', 'MB', 'Description for Material B', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (3, 'Material C', 'MC', 'Description for Material C', 1, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (4, 'Material D', 'MD', 'Description for Material D', 3, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (5, 'Material E', 'ME', 'Description for Material E', 1, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (6, 'Material F', 'NF', 'Description for Material F', 2, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (7, 'Material G', 'MG', 'Description for Material G', 3, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (8, 'Material H', 'MH', 'Description for Material H', 3, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (9, 'Material I', 'MI', 'Description for Material I', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (10, 'Material J', 'MJ', 'Description for Material J', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (11, 'Material K', 'MK', 'Description for Material K', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', true, '2026-01-23 22:43:26.698445+02', 'Some explanations ...');
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (12, 'Material L', 'ML', 'Description for Material L', 1, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (13, 'Material M', 'MM', 'Description for Material M', 1, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (14, 'Material N', 'MN', 'Description for Material N', 2, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (15, 'Material O', 'MO', 'Description for Material O', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (16, 'Material P', 'MP', 'Description for Material P', 3, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (17, 'Material Q', 'MQ', 'Description for Material Q', 3, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (18, 'Material R', 'MR', 'Description for Material R', 1, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (19, 'Material S', 'MS', 'Description for Material S', 2, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (20, 'Material T', 'MT', 'Description for Material T', 4, false, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (21, 'Finished Product A', 'FPA', 'A product made from various materials', 3, true, false, false, false, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (22, 'Concrete TS', 'CTS', 'Description for Concrete TS', 6, true, false, false, false, NULL, '2026-07-06 15:04:17.472048+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (24, 'Citric Acid Anhydrous', 'CAA', 'Occaecati iusto explicabo excepturi beatae quibusdam', 8, false, true, false, false, NULL, '2026-07-09 16:36:08.376573+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (25, 'Pavement Cors', 'PC', 'Excepturi beatae quibusdam', 10, false, false, false, false, NULL, '2026-07-11 22:47:51.622353+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (26, 'Aggregate TC', 'TC', 'Occaecati iusto explicabo excepturi beatae quibusdam', 12, false, true, false, false, NULL, '2026-07-17 20:35:52.843489+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (31, 'Type I Ultrapure Water', 'H2O01', 'ASTM Type I Ultrapure Water (18.2 MΩ·cm)', NULL, false, false, true, false, '7732-18-5', '2026-09-09 12:41:39.363522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (33, 'Catalyst Reagent Ag2SO4/H2SO4', 'COD02', 'Silver sulfate catalyst solution in sulfuric acid', NULL, false, false, true, false, '10294-26-5', '2026-09-09 16:35:09.369281+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (34, 'KHP Check Standard 500mg/L', 'COD04', 'Potassium hydrogen phthalate standard (500 mg/L O2)', NULL, false, false, true, false, '877-24-7', '2026-09-09 16:35:09.37007+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (35, 'Distilled Water Blank', 'COD05', 'Reagent grade distilled water for blanks and dilutions', NULL, false, false, true, false, '7732-18-5', '2026-09-09 16:35:09.371781+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (36, 'Ferrous Ammonium Sulfate', 'FAS02', 'Ferrous ammonium sulfate hexahydrate, ACS reagent grade for in-house titrant preparation', NULL, false, true, true, false, '7783-85-9', '2026-09-09 16:50:16.129883+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (28, 'Potassium Dichromate K2Cr2O7 (99.98 %)', 'PDC01', 'ACS Primary Standard Grade (99.98% purity)', NULL, false, false, true, false, '7778-50-9', '2026-09-09 12:41:39.363522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (29, 'Sulfuric Acid H2SO4 (98.0%)', 'H2SO4', 'Concentrated Sulfuric Acid (98.0% ACS Grade)', NULL, false, false, true, false, '7664-93-9', '2026-09-09 12:41:39.363522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (30, 'Ferroin Indicator Solution (0.025 M)', 'FER01', '0.025 M 1,10-Phenanthroline Ferrous Sulfate', NULL, false, false, true, false, '14634-91-5', '2026-09-09 12:41:39.363522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (38, 'Mercuric Sulfate', 'HGSO4', 'Mercuric Sulfate ACS Grade Powder', NULL, false, false, true, false, '7783-35-9', '2026-09-15 20:29:23.883828+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (39, 'Ultrapure Water', 'H2OUP', 'Ultrapure Water 18.2 MΩ·cm at 25.0°C', NULL, false, false, true, false, '7732-18-5', '2026-09-15 20:29:23.884648+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (32, 'Digestion Solution K2Cr2O7 (0.25 N)', 'COD01', 'Potassium dichromate digestion solution (0.04167 M/0.2500 N)', 13, false, false, true, false, '7778-50-9', '2026-09-09 16:35:09.354516+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (40, 'Wastewater Treatment Plant Effluent', 'WWTPE', 'Wastewater Treatment Plant Effluent', 13, false, false, false, false, NULL, '2026-09-17 13:01:00.266391+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (23, 'Outfall Pipeline #4', 'OP4', 'Wastewater Treatment Plant Effluent - Outfall Pipeline #4', 7, false, false, false, false, NULL, '2026-07-07 19:19:57.222801+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (27, 'FAS Titrant Solution (0.1 M)', 'FAS01', 'Ferrous ammonium sulfate titrant solution (~0.1000 M) for COD determination', 13, false, false, true, true, '7783-85-9', '2026-09-09 12:41:39.363522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (48, 'Manganous Sulfate Solution MnSO4 (480 g/L)', 'MSO4SOL', 'Manganous sulfate solution for Winkler DO method', NULL, false, false, true, false, '10034-96-5', '2026-10-13 11:45:02.463496+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (44, 'Cadmium Single-Element Standard Solution 100 mg/L', 'CDSTD100', 'NIST traceable Cadmium (Cd) stock standard solution for multi-element calibration curve preparation.', NULL, false, false, true, true, '7440-43-9', '2026-10-10 10:42:31.506562+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (45, 'Copper Single-Element Standard Solution 100 mg/L', 'CUSTD100', 'NIST traceable Copper (Cu) stock standard solution for multi-element calibration curve preparation.', NULL, false, false, true, true, '7440-50-8', '2026-10-10 10:42:31.506572+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (46, 'Lead Single-Element Standard Solution 100 mg/L', 'PBSTD100', 'NIST traceable Lead (Pb) stock standard solution for multi-element calibration curve preparation.', NULL, false, false, true, true, '7439-92-1', '2026-10-10 10:42:31.506584+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (41, 'Nitric Acid 65% Trace Metal Grade', 'HNO3TMG', 'Nitric acid used for sample acid digestion (EPA Method 200.2) and matrix matching in ICP-OES analysis.', NULL, false, false, true, false, '7697-37-2', '2026-10-10 10:42:31.502748+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (53, 'Sodium Azide Powder ACS', 'NAN3PWD', 'ACS Grade sodium azide powder for alkali-azide', NULL, false, true, true, false, '26628-22-8', '2026-10-13 11:45:02.525054+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (51, 'Sodium Hydroxide Pellets ACS', 'NAOHPWD', 'ACS Grade sodium hydroxide pellets for alkali-azide', NULL, false, true, true, false, '1310-73-2', '2026-10-13 11:45:02.498939+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (52, 'Sodium Iodide Crystal ACS', 'NAIPWD', 'ACS Grade sodium iodide crystals for alkali-azide', NULL, false, true, true, false, '7681-82-5', '2026-10-13 11:45:02.514732+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (43, 'Yttrium Internal Standard Stock Solution 1000 mg/L', 'YIS1000', 'High purity Yttrium (Y) standard solution used as internal standard spiking solution at lambda = 371.029 nm.', NULL, false, false, true, true, '7440-65-5', '2026-10-10 10:42:31.506553+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (47, 'Zinc Single-Element Standard Solution 100 mg/L', 'ZNSTD100', 'NIST traceable Zinc (Zn) stock standard solution for multi-element calibration curve preparation.', NULL, false, false, true, true, '7440-66-6', '2026-10-10 10:42:31.506592+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (50, 'Alkali-Azide Reagent Solution', 'AAZSOL', 'Alkali-azide solution containing NaOH, NaI, and NaN3', NULL, false, false, true, false, 'N/A', '2026-10-13 11:45:02.493512+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (49, 'Manganous Sulfate Monohydrate MnSO4*1H2O', 'MSO4PWD', 'ACS Grade powder for in-house Manganous Sulfate solution', NULL, false, true, true, false, '10034-96-5', '2026-10-13 11:45:02.489023+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (42, 'Hydrochloric Acid 37% Trace Metal Grade', 'HCLTMG', 'Hydrochloric acid used for sample acid digestion (EPA Method 200.2) and matrix matching in ICP-OES analysis.', NULL, false, false, true, false, '7647-01-0', '2026-10-10 10:42:31.506522+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (59, 'Potassium Iodate Primary Std', 'KIO3PWD', 'Primary Standard Grade 99.9% potassium iodate', NULL, false, true, true, true, '7758-05-6', '2026-10-13 11:45:02.543507+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (58, 'Potassium Iodate Sol 0.025N', 'KIO3SOL', 'Potassium iodate primary standard solution 0.0250 N', NULL, false, false, true, true, '7758-05-6', '2026-10-13 11:45:02.540752+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (60, 'Potassium Iodide Crystal ACS', 'KIPWD', 'ACS Grade potassium iodide, iodate-free', NULL, false, true, true, false, '7681-11-0', '2026-10-13 11:45:02.548334+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (55, 'Sodium Thiosulfate Pentahydrate', 'STSPWD', 'ACS Grade sodium thiosulfate pentahydrate Na2S2O3*5H2O for titrant', NULL, false, true, true, false, '10102-17-7', '2026-10-13 11:45:02.531508+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (57, 'Soluble Starch Powder ACS', 'STRPWD', 'Soluble starch powder for in-house indicator prep', NULL, false, true, true, false, '9005-84-9', '2026-10-13 11:45:02.536655+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (56, 'Starch Indicator Sol 1%', 'STRSOL', 'Freshly prepared 1% w/v starch indicator solution', NULL, false, false, true, false, '9005-84-9', '2026-10-13 11:45:02.53279+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (54, 'Sodium Thiosulfate Titrant 0.025N', 'STSSOL', 'Standard sodium thiosulfate Na2S2O3 titrant solution 0.0250 N', NULL, false, false, true, true, '10102-17-7', '2026-10-13 11:45:02.52711+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (61, 'Blank Water for Determination Of Dissolved Oxygen', 'WDO01', 'Freshly distilled or deionized water is used. Because standard distilled water absorbs atmospheric oxygen, it must be vigorously boiled and then cooled to prior to use to achieve a true oxygen baseline.', 16, false, false, true, true, NULL, '2026-10-14 19:13:25.916646+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (62, 'Outfall Pipeline #3', 'OP3', 'Wastewater Treatment Plant Effluent - Outfall Pipeline #3', 16, false, false, false, false, NULL, '2026-10-14 20:28:06.337933+03', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (74, 'L-Ascorbic Acid Powder ACS', 'ASCACDPWD', 'ACS reagent grade L-ascorbic acid for in-house preparation of 100 g/L reducing reagent (EN ISO 6878).', NULL, false, true, true, false, '50-81-7', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (75, 'Ammonium Heptamolybdate Tetrahydrate', 'AMMMOLPWD', 'ACS reagent grade ammonium molybdate tetrahydrate for in-house acid molybdate reagent (EN ISO 6878).', NULL, false, true, true, false, '12054-85-2', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (76, 'Antimony Potassium Tartrate Hemihydrate', 'SBKTARPWD', 'ACS reagent grade antimony potassium tartrate hemihydrate catalyst for EN ISO 6878 molybdate reagent.', NULL, false, true, true, false, '28300-74-5', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (77, 'Potassium Peroxodisulfate ACS', 'K2S2O8PWD', 'ACS reagent grade potassium peroxodisulfate oxidizing reagent for total phosphorus digestion (EN ISO 6878).', NULL, false, true, true, false, '7727-21-1', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (78, 'Orthophosphate Stock Standard 50 mg/L P', 'PO4STD50', 'Ready-made certified reference stock standard solution (50 mg/L PO4-P) for EN ISO 6878 calibration.', NULL, false, false, true, true, '7778-77-0', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (79, 'Orthophosphate Working Standard 1.0 mg/L P', 'PO4STD1', 'Ready-made or batch-prepared 1.0 mg/L PO4-P working standard for calibration and ICV/CCV checks.', NULL, false, false, true, false, '7778-77-0', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (80, 'Ascorbic Acid Reagent Solution 100 g/L', 'ASCACDSOL', 'Ready-made or in-house prepared 100 g/L ascorbic acid reducing reagent (EN ISO 6878).', NULL, false, false, true, false, '50-81-7', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (81, 'Acid Molybdate Reagent Solution (Sb)', 'ACDMOLSOL', 'Ready-made or in-house prepared acid molybdate solution with antimony catalyst (EN ISO 6878).', NULL, false, false, true, false, '12054-85-2', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (82, 'Potassium Peroxodisulfate Digestion Sol 50 g/L', 'K2S2O8SOL', 'Ready-made or in-house prepared 50 g/L peroxodisulfate digestion solution for total phosphorus.', NULL, false, false, true, false, '7727-21-1', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);
INSERT INTO public.materials OVERRIDING SYSTEM VALUE VALUES (73, 'Potassium Dihydrogen Phosphate KH2PO4', 'KH2PO4PWD', 'Primary standard grade salt for preparing orthophosphate calibration standards per EN ISO 6878:2004.', NULL, false, true, true, true, '7778-77-0', '2026-11-19 15:13:42.498632+02', false, NULL, NULL);


--
-- Data for Name: measurement_equipments; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurement_equipments VALUES (59, 4);
INSERT INTO public.measurement_equipments VALUES (59, 19);
INSERT INTO public.measurement_equipments VALUES (59, 23);
INSERT INTO public.measurement_equipments VALUES (60, 19);
INSERT INTO public.measurement_equipments VALUES (60, 20);
INSERT INTO public.measurement_equipments VALUES (60, 23);
INSERT INTO public.measurement_equipments VALUES (60, 24);
INSERT INTO public.measurement_equipments VALUES (60, 25);
INSERT INTO public.measurement_equipments VALUES (60, 26);
INSERT INTO public.measurement_equipments VALUES (60, 27);
INSERT INTO public.measurement_equipments VALUES (61, 16);
INSERT INTO public.measurement_equipments VALUES (61, 17);
INSERT INTO public.measurement_equipments VALUES (61, 18);
INSERT INTO public.measurement_equipments VALUES (61, 19);
INSERT INTO public.measurement_equipments VALUES (61, 20);
INSERT INTO public.measurement_equipments VALUES (62, 4);
INSERT INTO public.measurement_equipments VALUES (62, 19);
INSERT INTO public.measurement_equipments VALUES (62, 23);
INSERT INTO public.measurement_equipments VALUES (63, 16);
INSERT INTO public.measurement_equipments VALUES (63, 17);
INSERT INTO public.measurement_equipments VALUES (63, 18);
INSERT INTO public.measurement_equipments VALUES (63, 19);
INSERT INTO public.measurement_equipments VALUES (63, 20);
INSERT INTO public.measurement_equipments VALUES (64, 18);
INSERT INTO public.measurement_equipments VALUES (64, 32);
INSERT INTO public.measurement_equipments VALUES (64, 33);
INSERT INTO public.measurement_equipments VALUES (65, 18);
INSERT INTO public.measurement_equipments VALUES (65, 19);
INSERT INTO public.measurement_equipments VALUES (65, 27);
INSERT INTO public.measurement_equipments VALUES (65, 34);
INSERT INTO public.measurement_equipments VALUES (65, 35);
INSERT INTO public.measurement_equipments VALUES (65, 36);
INSERT INTO public.measurement_equipments VALUES (66, 32);
INSERT INTO public.measurement_equipments VALUES (66, 33);
INSERT INTO public.measurement_equipments VALUES (68, 1);
INSERT INTO public.measurement_equipments VALUES (68, 11);
INSERT INTO public.measurement_equipments VALUES (68, 12);
INSERT INTO public.measurement_equipments VALUES (69, 5);


--
-- Data for Name: measurement_params; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurement_params VALUES (41, 7, 31, 0, 534, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366396+03');
INSERT INTO public.measurement_params VALUES (42, 8, 28, 0, 740, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366569+03');
INSERT INTO public.measurement_params VALUES (42, 8, 38, 0, 4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366572+03');
INSERT INTO public.measurement_params VALUES (42, 8, 29, 0, 456, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366574+03');
INSERT INTO public.measurement_params VALUES (42, 8, 30, 0, 555, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366574+03');
INSERT INTO public.measurement_params VALUES (42, 8, 30, 1, 777, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366575+03');
INSERT INTO public.measurement_params VALUES (42, 8, 30, 2, 888, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366576+03');
INSERT INTO public.measurement_params VALUES (42, 8, 36, 0, 555, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366576+03');
INSERT INTO public.measurement_params VALUES (42, 8, 36, 1, 777, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366577+03');
INSERT INTO public.measurement_params VALUES (42, 8, 36, 2, 888, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366577+03');
INSERT INTO public.measurement_params VALUES (42, 8, 39, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366578+03');
INSERT INTO public.measurement_params VALUES (42, 8, 39, 1, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366579+03');
INSERT INTO public.measurement_params VALUES (42, 8, 39, 2, 3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366579+03');
INSERT INTO public.measurement_params VALUES (42, 8, 40, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36658+03');
INSERT INTO public.measurement_params VALUES (9, 3, 3, 0, 8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36658+03');
INSERT INTO public.measurement_params VALUES (9, 3, 19, 0, 456.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366581+03');
INSERT INTO public.measurement_params VALUES (9, 3, 1, 0, 3653.6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366581+03');
INSERT INTO public.measurement_params VALUES (9, 3, 2, 0, 464.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366582+03');
INSERT INTO public.measurement_params VALUES (18, 3, 3, 0, 23, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366583+03');
INSERT INTO public.measurement_params VALUES (18, 3, 19, 0, 456.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366583+03');
INSERT INTO public.measurement_params VALUES (18, 3, 1, 0, 10504.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366584+03');
INSERT INTO public.measurement_params VALUES (18, 3, 2, 0, 479.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366584+03');
INSERT INTO public.measurement_params VALUES (6, 1, 6, 0, 3645640, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366585+03');
INSERT INTO public.measurement_params VALUES (6, 1, 7, 0, 567567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366586+03');
INSERT INTO public.measurement_params VALUES (6, 1, 8, 0, 4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366586+03');
INSERT INTO public.measurement_params VALUES (6, 1, 9, 0, 567567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366587+03');
INSERT INTO public.measurement_params VALUES (6, 1, 10, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366587+03');
INSERT INTO public.measurement_params VALUES (6, 1, 11, 0, 42.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366588+03');
INSERT INTO public.measurement_params VALUES (6, 1, 3, 0, 567609, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366589+03');
INSERT INTO public.measurement_params VALUES (7, 1, 6, 0, 4564, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366589+03');
INSERT INTO public.measurement_params VALUES (7, 1, 7, 0, 45645, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36659+03');
INSERT INTO public.measurement_params VALUES (7, 1, 8, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36659+03');
INSERT INTO public.measurement_params VALUES (7, 1, 9, 0, 45645, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366591+03');
INSERT INTO public.measurement_params VALUES (7, 1, 10, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366592+03');
INSERT INTO public.measurement_params VALUES (7, 1, 11, 0, 14.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366592+03');
INSERT INTO public.measurement_params VALUES (7, 1, 3, 0, 45660.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366593+03');
INSERT INTO public.measurement_params VALUES (5, 1, 6, 0, 145, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366593+03');
INSERT INTO public.measurement_params VALUES (5, 1, 7, 0, 345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366596+03');
INSERT INTO public.measurement_params VALUES (5, 1, 8, 0, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366596+03');
INSERT INTO public.measurement_params VALUES (5, 1, 9, 0, 345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366597+03');
INSERT INTO public.measurement_params VALUES (5, 1, 10, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366598+03');
INSERT INTO public.measurement_params VALUES (5, 1, 11, 0, 45.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366598+03');
INSERT INTO public.measurement_params VALUES (5, 1, 3, 0, 391.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366599+03');
INSERT INTO public.measurement_params VALUES (8, 2, 12, 0, 6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366599+03');
INSERT INTO public.measurement_params VALUES (8, 2, 13, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3666+03');
INSERT INTO public.measurement_params VALUES (8, 2, 14, 0, 18, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366601+03');
INSERT INTO public.measurement_params VALUES (8, 2, 1, 0, 18, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366601+03');
INSERT INTO public.measurement_params VALUES (15, 3, 3, 0, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366602+03');
INSERT INTO public.measurement_params VALUES (15, 3, 19, 0, 234.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366602+03');
INSERT INTO public.measurement_params VALUES (15, 3, 1, 0, 1172.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366603+03');
INSERT INTO public.measurement_params VALUES (15, 3, 2, 0, 239.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366607+03');
INSERT INTO public.measurement_params VALUES (31, 2, 12, 0, 4654, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366608+03');
INSERT INTO public.measurement_params VALUES (31, 2, 13, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366609+03');
INSERT INTO public.measurement_params VALUES (31, 2, 14, 0, 456, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366609+03');
INSERT INTO public.measurement_params VALUES (31, 2, 1, 0, 4654, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36661+03');
INSERT INTO public.measurement_params VALUES (17, 1, 6, 0, 567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36661+03');
INSERT INTO public.measurement_params VALUES (17, 1, 7, 0, 567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366611+03');
INSERT INTO public.measurement_params VALUES (17, 1, 8, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366612+03');
INSERT INTO public.measurement_params VALUES (17, 1, 9, 0, 67867, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366612+03');
INSERT INTO public.measurement_params VALUES (17, 1, 10, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366613+03');
INSERT INTO public.measurement_params VALUES (17, 1, 11, 0, 45.3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366613+03');
INSERT INTO public.measurement_params VALUES (17, 1, 3, 0, 1134, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366614+03');
INSERT INTO public.measurement_params VALUES (12, 1, 6, 0, 45645, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366615+03');
INSERT INTO public.measurement_params VALUES (12, 1, 7, 0, 456456, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366615+03');
INSERT INTO public.measurement_params VALUES (12, 1, 8, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366616+03');
INSERT INTO public.measurement_params VALUES (12, 1, 9, 0, 45645, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366616+03');
INSERT INTO public.measurement_params VALUES (12, 1, 10, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366617+03');
INSERT INTO public.measurement_params VALUES (13, 2, 12, 0, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366618+03');
INSERT INTO public.measurement_params VALUES (13, 2, 13, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366618+03');
INSERT INTO public.measurement_params VALUES (13, 2, 14, 0, 456567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366619+03');
INSERT INTO public.measurement_params VALUES (13, 2, 1, 0, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366619+03');
INSERT INTO public.measurement_params VALUES (22, 1, 6, 0, 34534, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366621+03');
INSERT INTO public.measurement_params VALUES (22, 1, 7, 0, 6456, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366622+03');
INSERT INTO public.measurement_params VALUES (25, 1, 6, 0, 75675, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366622+03');
INSERT INTO public.measurement_params VALUES (20, 2, 12, 0, 25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366623+03');
INSERT INTO public.measurement_params VALUES (20, 2, 13, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366624+03');
INSERT INTO public.measurement_params VALUES (20, 2, 14, 0, 789, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366624+03');
INSERT INTO public.measurement_params VALUES (20, 2, 1, 0, 789, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366625+03');
INSERT INTO public.measurement_params VALUES (21, 3, 3, 0, 89, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366625+03');
INSERT INTO public.measurement_params VALUES (21, 3, 19, 0, 456.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366626+03');
INSERT INTO public.measurement_params VALUES (21, 3, 1, 0, 40646.3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366626+03');
INSERT INTO public.measurement_params VALUES (21, 3, 2, 0, 545.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366627+03');
INSERT INTO public.measurement_params VALUES (28, 2, 12, 0, 5345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366628+03');
INSERT INTO public.measurement_params VALUES (28, 2, 13, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366628+03');
INSERT INTO public.measurement_params VALUES (28, 2, 14, 0, 56756, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366629+03');
INSERT INTO public.measurement_params VALUES (28, 2, 1, 0, 5345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366629+03');
INSERT INTO public.measurement_params VALUES (27, 3, 3, 0, 167, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36663+03');
INSERT INTO public.measurement_params VALUES (27, 3, 19, 0, 456.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366631+03');
INSERT INTO public.measurement_params VALUES (27, 3, 1, 0, 76268.9, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366631+03');
INSERT INTO public.measurement_params VALUES (27, 3, 2, 0, 623.7, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366671+03');
INSERT INTO public.measurement_params VALUES (40, 7, 38, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366672+03');
INSERT INTO public.measurement_params VALUES (40, 7, 29, 0, 45, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366673+03');
INSERT INTO public.measurement_params VALUES (40, 7, 30, 0, 2222, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366674+03');
INSERT INTO public.measurement_params VALUES (40, 7, 30, 1, 3333, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366674+03');
INSERT INTO public.measurement_params VALUES (40, 7, 30, 2, 444, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366675+03');
INSERT INTO public.measurement_params VALUES (40, 7, 36, 0, 2222, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366675+03');
INSERT INTO public.measurement_params VALUES (40, 7, 36, 1, 3333, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366676+03');
INSERT INTO public.measurement_params VALUES (40, 7, 36, 2, 444, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366677+03');
INSERT INTO public.measurement_params VALUES (40, 7, 31, 0, 56, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366677+03');
INSERT INTO public.measurement_params VALUES (40, 7, 28, 0, 1999.67, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366678+03');
INSERT INTO public.measurement_params VALUES (40, 7, 37, 0, 224422, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366678+03');
INSERT INTO public.measurement_params VALUES (40, 7, 37, 1, 336633, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366679+03');
INSERT INTO public.measurement_params VALUES (40, 7, 37, 2, 44844, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36668+03');
INSERT INTO public.measurement_params VALUES (51, 8, 41, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36668+03');
INSERT INTO public.measurement_params VALUES (51, 8, 38, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366681+03');
INSERT INTO public.measurement_params VALUES (51, 8, 29, 0, 56756, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366683+03');
INSERT INTO public.measurement_params VALUES (51, 8, 30, 0, 6756, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366684+03');
INSERT INTO public.measurement_params VALUES (51, 8, 30, 1, 565, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366684+03');
INSERT INTO public.measurement_params VALUES (51, 8, 30, 2, 56756, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366685+03');
INSERT INTO public.measurement_params VALUES (51, 8, 30, 3, 3423, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366685+03');
INSERT INTO public.measurement_params VALUES (51, 8, 30, 4, 545, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366686+03');
INSERT INTO public.measurement_params VALUES (51, 8, 36, 0, 56567, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366687+03');
INSERT INTO public.measurement_params VALUES (51, 8, 36, 1, 4343, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366687+03');
INSERT INTO public.measurement_params VALUES (51, 8, 36, 2, 434, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366688+03');
INSERT INTO public.measurement_params VALUES (51, 8, 36, 3, 345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366688+03');
INSERT INTO public.measurement_params VALUES (51, 8, 36, 4, 53545, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366689+03');
INSERT INTO public.measurement_params VALUES (51, 8, 31, 0, 5657, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36669+03');
INSERT INTO public.measurement_params VALUES (51, 8, 39, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36669+03');
INSERT INTO public.measurement_params VALUES (51, 8, 39, 1, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366691+03');
INSERT INTO public.measurement_params VALUES (51, 8, 39, 2, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366691+03');
INSERT INTO public.measurement_params VALUES (51, 8, 39, 3, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366692+03');
INSERT INTO public.measurement_params VALUES (51, 8, 39, 4, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366692+03');
INSERT INTO public.measurement_params VALUES (51, 8, 40, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366693+03');
INSERT INTO public.measurement_params VALUES (51, 8, 40, 1, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366694+03');
INSERT INTO public.measurement_params VALUES (51, 8, 40, 2, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366694+03');
INSERT INTO public.measurement_params VALUES (51, 8, 40, 3, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366695+03');
INSERT INTO public.measurement_params VALUES (51, 8, 40, 4, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366695+03');
INSERT INTO public.measurement_params VALUES (51, 8, 28, 0, 13609, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366696+03');
INSERT INTO public.measurement_params VALUES (51, 8, 37, 0, 703443000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366697+03');
INSERT INTO public.measurement_params VALUES (51, 8, 37, 1, 56635500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366697+03');
INSERT INTO public.measurement_params VALUES (51, 8, 37, 2, 3223700000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366698+03');
INSERT INTO public.measurement_params VALUES (51, 8, 37, 3, 196227000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366698+03');
INSERT INTO public.measurement_params VALUES (51, 8, 37, 4, 333836000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366699+03');
INSERT INTO public.measurement_params VALUES (50, 7, 38, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3667+03');
INSERT INTO public.measurement_params VALUES (50, 7, 29, 0, 756756, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3667+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 0, 123, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366701+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 1, 43, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366701+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 2, 111, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366702+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 3, 534, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366703+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 4, 345, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366704+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 5, 534, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366705+03');
INSERT INTO public.measurement_params VALUES (50, 7, 30, 6, 432, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366706+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 0, 333, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366706+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 1, 555, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366707+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 2, 45, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366707+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 3, 700, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366708+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 4, 45, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366709+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 5, 452, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366709+03');
INSERT INTO public.measurement_params VALUES (50, 7, 36, 6, 54, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36671+03');
INSERT INTO public.measurement_params VALUES (50, 7, 31, 0, 34.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36671+03');
INSERT INTO public.measurement_params VALUES (50, 7, 28, 0, 303.143, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366711+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 0, 93092600, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366712+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 1, 32559800, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366712+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 2, 84001500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366713+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 3, 404132000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366713+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 4, 261082000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366714+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 5, 404123000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366714+03');
INSERT INTO public.measurement_params VALUES (50, 7, 37, 6, 326920000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366715+03');
INSERT INTO public.measurement_params VALUES (54, 10, 46, 0, 150.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366716+03');
INSERT INTO public.measurement_params VALUES (54, 10, 47, 0, 149.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366716+03');
INSERT INTO public.measurement_params VALUES (54, 10, 48, 0, 300.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366717+03');
INSERT INTO public.measurement_params VALUES (54, 10, 49, 0, 299.9, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366717+03');
INSERT INTO public.measurement_params VALUES (54, 10, 50, 0, 785.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366718+03');
INSERT INTO public.measurement_params VALUES (54, 10, 51, 0, 44.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366719+03');
INSERT INTO public.measurement_params VALUES (54, 10, 52, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366719+03');
INSERT INTO public.measurement_params VALUES (55, 11, 53, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36672+03');
INSERT INTO public.measurement_params VALUES (55, 11, 53, 1, 0.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36672+03');
INSERT INTO public.measurement_params VALUES (55, 11, 53, 2, 0.25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366721+03');
INSERT INTO public.measurement_params VALUES (55, 11, 53, 3, 0.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366721+03');
INSERT INTO public.measurement_params VALUES (55, 11, 54, 0, 25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366722+03');
INSERT INTO public.measurement_params VALUES (55, 11, 54, 1, 13, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366726+03');
INSERT INTO public.measurement_params VALUES (55, 11, 54, 2, 6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366726+03');
INSERT INTO public.measurement_params VALUES (55, 11, 54, 3, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366727+03');
INSERT INTO public.measurement_params VALUES (55, 11, 55, 0, 25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366729+03');
INSERT INTO public.measurement_params VALUES (55, 11, 56, 0, 3.27, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36673+03');
INSERT INTO public.measurement_params VALUES (55, 11, 57, 0, 4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36673+03');
INSERT INTO public.measurement_params VALUES (55, 11, 58, 0, 25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366731+03');
INSERT INTO public.measurement_params VALUES (55, 11, 58, 1, 26, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366771+03');
INSERT INTO public.measurement_params VALUES (55, 11, 58, 2, 24, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366772+03');
INSERT INTO public.measurement_params VALUES (55, 11, 58, 3, 25, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366773+03');
INSERT INTO public.measurement_params VALUES (56, 12, 59, 0, 12.4502, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366773+03');
INSERT INTO public.measurement_params VALUES (56, 12, 59, 1, 11.8905, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366774+03');
INSERT INTO public.measurement_params VALUES (56, 12, 59, 2, 13.1104, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366774+03');
INSERT INTO public.measurement_params VALUES (56, 12, 59, 3, 12.0231, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366775+03');
INSERT INTO public.measurement_params VALUES (56, 12, 59, 4, 12.7844, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366776+03');
INSERT INTO public.measurement_params VALUES (56, 12, 60, 0, 17.4502, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366776+03');
INSERT INTO public.measurement_params VALUES (56, 12, 60, 1, 16.8905, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366777+03');
INSERT INTO public.measurement_params VALUES (56, 12, 60, 2, 18.1104, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366777+03');
INSERT INTO public.measurement_params VALUES (56, 12, 60, 3, 17.0231, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366778+03');
INSERT INTO public.measurement_params VALUES (56, 12, 60, 4, 17.7844, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366779+03');
INSERT INTO public.measurement_params VALUES (56, 12, 61, 0, 17.4302, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366779+03');
INSERT INTO public.measurement_params VALUES (56, 12, 61, 1, 16.8715, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36678+03');
INSERT INTO public.measurement_params VALUES (56, 12, 61, 2, 18.0894, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36678+03');
INSERT INTO public.measurement_params VALUES (56, 12, 61, 3, 17.0011, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366781+03');
INSERT INTO public.measurement_params VALUES (56, 12, 61, 4, 17.7664, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366781+03');
INSERT INTO public.measurement_params VALUES (56, 12, 62, 0, 0.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366782+03');
INSERT INTO public.measurement_params VALUES (56, 12, 62, 1, 0.38, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366783+03');
INSERT INTO public.measurement_params VALUES (56, 12, 62, 2, 0.42, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366783+03');
INSERT INTO public.measurement_params VALUES (56, 12, 62, 3, 0.44, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366784+03');
INSERT INTO public.measurement_params VALUES (56, 12, 62, 4, 0.36, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366784+03');
INSERT INTO public.measurement_params VALUES (56, 12, 63, 0, 0.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366785+03');
INSERT INTO public.measurement_params VALUES (56, 12, 64, 0, 0.032, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366786+03');
INSERT INTO public.measurement_params VALUES (56, 12, 65, 0, 5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366786+03');
INSERT INTO public.measurement_params VALUES (57, 13, 66, 0, 52.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366787+03');
INSERT INTO public.measurement_params VALUES (57, 13, 66, 1, 49.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366787+03');
INSERT INTO public.measurement_params VALUES (57, 13, 66, 2, 50.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366788+03');
INSERT INTO public.measurement_params VALUES (57, 13, 66, 3, 51.6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366788+03');
INSERT INTO public.measurement_params VALUES (57, 13, 67, 0, 1201.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36679+03');
INSERT INTO public.measurement_params VALUES (57, 13, 67, 1, 1195.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366791+03');
INSERT INTO public.measurement_params VALUES (57, 13, 67, 2, 1210.6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366792+03');
INSERT INTO public.measurement_params VALUES (57, 13, 67, 3, 1204.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366792+03');
INSERT INTO public.measurement_params VALUES (57, 13, 68, 0, 1206.8, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366793+03');
INSERT INTO public.measurement_params VALUES (57, 13, 68, 1, 1202.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366793+03');
INSERT INTO public.measurement_params VALUES (57, 13, 68, 2, 1215.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366794+03');
INSERT INTO public.measurement_params VALUES (57, 13, 68, 3, 1210.9, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366795+03');
INSERT INTO public.measurement_params VALUES (57, 13, 69, 0, 687.3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366795+03');
INSERT INTO public.measurement_params VALUES (57, 13, 69, 1, 681.9, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366796+03');
INSERT INTO public.measurement_params VALUES (57, 13, 69, 2, 694.4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366796+03');
INSERT INTO public.measurement_params VALUES (57, 13, 69, 3, 688.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366797+03');
INSERT INTO public.measurement_params VALUES (57, 13, 72, 0, 51.0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366797+03');
INSERT INTO public.measurement_params VALUES (57, 13, 73, 0, 2.312, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366798+03');
INSERT INTO public.measurement_params VALUES (57, 13, 73, 1, 2.298, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366799+03');
INSERT INTO public.measurement_params VALUES (57, 13, 73, 2, 2.325, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366799+03');
INSERT INTO public.measurement_params VALUES (57, 13, 73, 3, 2.305, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3668+03');
INSERT INTO public.measurement_params VALUES (57, 13, 74, 0, 0.47, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3668+03');
INSERT INTO public.measurement_params VALUES (57, 13, 75, 0, 4, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366801+03');
INSERT INTO public.measurement_params VALUES (57, 13, 76, 0, 93.9, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366802+03');
INSERT INTO public.measurement_params VALUES (57, 13, 77, 0, 93.9928, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366802+03');
INSERT INTO public.measurement_params VALUES (57, 13, 77, 1, 93.4131, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366803+03');
INSERT INTO public.measurement_params VALUES (57, 13, 77, 2, 94.5100, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366803+03');
INSERT INTO public.measurement_params VALUES (57, 13, 77, 3, 93.6974, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366804+03');
INSERT INTO public.measurement_params VALUES (58, 14, 78, 0, 5015, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366805+03');
INSERT INTO public.measurement_params VALUES (58, 14, 79, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366805+03');
INSERT INTO public.measurement_params VALUES (58, 14, 80, 0, 250, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366806+03');
INSERT INTO public.measurement_params VALUES (58, 14, 81, 0, 2000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366807+03');
INSERT INTO public.measurement_params VALUES (58, 14, 82, 0, 3500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366807+03');
INSERT INTO public.measurement_params VALUES (58, 14, 83, 0, 4510, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366808+03');
INSERT INTO public.measurement_params VALUES (58, 14, 84, 0, 5010, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366808+03');
INSERT INTO public.measurement_params VALUES (58, 14, 85, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366809+03');
INSERT INTO public.measurement_params VALUES (58, 14, 86, 0, 250, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36681+03');
INSERT INTO public.measurement_params VALUES (58, 14, 87, 0, 1750, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36681+03');
INSERT INTO public.measurement_params VALUES (58, 14, 88, 0, 1500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366813+03');
INSERT INTO public.measurement_params VALUES (58, 14, 89, 0, 1010, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366813+03');
INSERT INTO public.measurement_params VALUES (58, 14, 90, 0, 500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366814+03');
INSERT INTO public.measurement_params VALUES (58, 14, 91, 0, 100, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366815+03');
INSERT INTO public.measurement_params VALUES (58, 14, 92, 0, 95, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366815+03');
INSERT INTO public.measurement_params VALUES (58, 14, 93, 0, 60, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366816+03');
INSERT INTO public.measurement_params VALUES (58, 14, 94, 0, 30, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366816+03');
INSERT INTO public.measurement_params VALUES (58, 14, 95, 0, 10.1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366817+03');
INSERT INTO public.measurement_params VALUES (58, 14, 96, 0, 0.10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366818+03');
INSERT INTO public.measurement_params VALUES (59, 15, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366818+03');
INSERT INTO public.measurement_params VALUES (59, 15, 103, 0, 48.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366819+03');
INSERT INTO public.measurement_params VALUES (59, 15, 107, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366819+03');
INSERT INTO public.measurement_params VALUES (59, 15, 107, 1, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36682+03');
INSERT INTO public.measurement_params VALUES (59, 15, 107, 2, 20.06, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366821+03');
INSERT INTO public.measurement_params VALUES (59, 15, 108, 0, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366821+03');
INSERT INTO public.measurement_params VALUES (59, 15, 108, 1, 20.06, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366822+03');
INSERT INTO public.measurement_params VALUES (59, 15, 108, 2, 30.09, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366822+03');
INSERT INTO public.measurement_params VALUES (59, 15, 109, 0, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366823+03');
INSERT INTO public.measurement_params VALUES (59, 15, 109, 1, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366823+03');
INSERT INTO public.measurement_params VALUES (59, 15, 109, 2, 10.03, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366824+03');
INSERT INTO public.measurement_params VALUES (59, 15, 110, 0, 0.016667, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366825+03');
INSERT INTO public.measurement_params VALUES (59, 15, 111, 0, 0.099604, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366825+03');
INSERT INTO public.measurement_params VALUES (59, 15, 111, 1, 0.099802, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366826+03');
INSERT INTO public.measurement_params VALUES (59, 15, 111, 2, 0.099703, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366826+03');
INSERT INTO public.measurement_params VALUES (59, 15, 112, 0, 0.099703, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366827+03');
INSERT INTO public.measurement_params VALUES (59, 15, 113, 0, 0.000099, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366828+03');
INSERT INTO public.measurement_params VALUES (59, 15, 114, 0, 0.10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366829+03');
INSERT INTO public.measurement_params VALUES (59, 15, 115, 0, 1.2258, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36683+03');
INSERT INTO public.measurement_params VALUES (59, 15, 116, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36683+03');
INSERT INTO public.measurement_params VALUES (59, 15, 116, 1, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366831+03');
INSERT INTO public.measurement_params VALUES (59, 15, 116, 2, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366831+03');
INSERT INTO public.measurement_params VALUES (59, 15, 117, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366832+03');
INSERT INTO public.measurement_params VALUES (60, 16, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366833+03');
INSERT INTO public.measurement_params VALUES (60, 16, 103, 0, 48.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366833+03');
INSERT INTO public.measurement_params VALUES (60, 16, 104, 0, 0.51, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366835+03');
INSERT INTO public.measurement_params VALUES (60, 16, 118, 0, 14.2851, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366836+03');
INSERT INTO public.measurement_params VALUES (60, 16, 119, 0, 26.5448, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366836+03');
INSERT INTO public.measurement_params VALUES (60, 16, 120, 0, 1, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366837+03');
INSERT INTO public.measurement_params VALUES (60, 16, 121, 0, 0.2502, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366838+03');
INSERT INTO public.measurement_params VALUES (60, 16, 122, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366838+03');
INSERT INTO public.measurement_params VALUES (60, 16, 123, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366839+03');
INSERT INTO public.measurement_params VALUES (60, 16, 123, 1, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366839+03');
INSERT INTO public.measurement_params VALUES (60, 16, 123, 2, 0, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36684+03');
INSERT INTO public.measurement_params VALUES (60, 16, 124, 0, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366841+03');
INSERT INTO public.measurement_params VALUES (60, 16, 124, 1, 20, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366841+03');
INSERT INTO public.measurement_params VALUES (60, 16, 124, 2, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366842+03');
INSERT INTO public.measurement_params VALUES (60, 16, 125, 0, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366843+03');
INSERT INTO public.measurement_params VALUES (60, 16, 125, 1, 9.98, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366843+03');
INSERT INTO public.measurement_params VALUES (60, 16, 125, 2, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366844+03');
INSERT INTO public.measurement_params VALUES (60, 16, 126, 0, 0.0416734, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366846+03');
INSERT INTO public.measurement_params VALUES (60, 16, 127, 0, 0.250040, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366847+03');
INSERT INTO public.measurement_params VALUES (60, 16, 128, 0, 0.0638, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366848+03');
INSERT INTO public.measurement_params VALUES (60, 16, 129, 0, 0.02, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366848+03');
INSERT INTO public.measurement_params VALUES (60, 16, 130, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366849+03');
INSERT INTO public.measurement_params VALUES (60, 16, 131, 0, 0.200, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366849+03');
INSERT INTO public.measurement_params VALUES (60, 16, 132, 0, 10.00, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.36685+03');
INSERT INTO public.measurement_params VALUES (60, 16, 133, 0, 0.041700, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366851+03');
INSERT INTO public.measurement_params VALUES (60, 16, 135, 0, 0.0417, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366851+03');
INSERT INTO public.measurement_params VALUES (60, 16, 136, 0, 0.2500, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366852+03');
INSERT INTO public.measurement_params VALUES (61, 17, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366852+03');
INSERT INTO public.measurement_params VALUES (61, 17, 103, 0, 52, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366853+03');
INSERT INTO public.measurement_params VALUES (61, 17, 104, 0, 0.51, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366854+03');
INSERT INTO public.measurement_params VALUES (61, 17, 105, 0, 96.2, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366854+03');
INSERT INTO public.measurement_params VALUES (61, 17, 137, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366855+03');
INSERT INTO public.measurement_params VALUES (61, 17, 138, 0, 14.85, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366855+03');
INSERT INTO public.measurement_params VALUES (61, 17, 139, 0, 13.65, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366856+03');
INSERT INTO public.measurement_params VALUES (61, 17, 140, 0, 8.6, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366857+03');
INSERT INTO public.measurement_params VALUES (61, 17, 141, 0, 0.1002, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366857+03');
INSERT INTO public.measurement_params VALUES (61, 17, 143, 0, 100.200000, true, NULL, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.366858+03');
INSERT INTO public.measurement_params VALUES (62, 21, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632518+03');
INSERT INTO public.measurement_params VALUES (62, 21, 103, 0, 48.2, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632532+03');
INSERT INTO public.measurement_params VALUES (62, 21, 107, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632401+03');
INSERT INTO public.measurement_params VALUES (62, 21, 107, 1, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632421+03');
INSERT INTO public.measurement_params VALUES (62, 21, 107, 2, 20.06, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632439+03');
INSERT INTO public.measurement_params VALUES (62, 21, 108, 0, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632453+03');
INSERT INTO public.measurement_params VALUES (62, 21, 108, 1, 20.06, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632467+03');
INSERT INTO public.measurement_params VALUES (62, 21, 108, 2, 30.09, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632486+03');
INSERT INTO public.measurement_params VALUES (62, 21, 109, 0, 10.04, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632545+03');
INSERT INTO public.measurement_params VALUES (62, 21, 109, 1, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632559+03');
INSERT INTO public.measurement_params VALUES (62, 21, 109, 2, 10.03, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632572+03');
INSERT INTO public.measurement_params VALUES (62, 21, 110, 0, 0.016667, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632585+03');
INSERT INTO public.measurement_params VALUES (62, 21, 111, 0, 0.099604, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632599+03');
INSERT INTO public.measurement_params VALUES (62, 21, 111, 1, 0.099802, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632611+03');
INSERT INTO public.measurement_params VALUES (62, 21, 111, 2, 0.099703, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632626+03');
INSERT INTO public.measurement_params VALUES (62, 21, 113, 0, 0.000099, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632661+03');
INSERT INTO public.measurement_params VALUES (62, 21, 114, 0, 0.10, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632675+03');
INSERT INTO public.measurement_params VALUES (62, 21, 115, 0, 1.2258, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632503+03');
INSERT INTO public.measurement_params VALUES (62, 21, 116, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.626873+03');
INSERT INTO public.measurement_params VALUES (62, 21, 116, 1, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632314+03');
INSERT INTO public.measurement_params VALUES (62, 21, 116, 2, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632381+03');
INSERT INTO public.measurement_params VALUES (62, 21, 117, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632687+03');
INSERT INTO public.measurement_params VALUES (62, 21, 149, 0, 0.099703, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 16:32:31.632645+03');
INSERT INTO public.measurement_params VALUES (63, 22, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.171787+03');
INSERT INTO public.measurement_params VALUES (63, 22, 103, 0, 52, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.17183+03');
INSERT INTO public.measurement_params VALUES (63, 22, 104, 0, 0.51, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.171854+03');
INSERT INTO public.measurement_params VALUES (63, 22, 105, 0, 95.7, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.171869+03');
INSERT INTO public.measurement_params VALUES (63, 22, 137, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.170386+03');
INSERT INTO public.measurement_params VALUES (63, 22, 138, 0, 14.85, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.17059+03');
INSERT INTO public.measurement_params VALUES (63, 22, 139, 0, 13.65, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.17062+03');
INSERT INTO public.measurement_params VALUES (63, 22, 140, 0, 8.6, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.170645+03');
INSERT INTO public.measurement_params VALUES (63, 22, 143, 0, 99.70300000, true, NULL, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.171893+03');
INSERT INTO public.measurement_params VALUES (63, 22, 149, 0, 0.099703, true, 17, NULL, NULL, NULL, 1, '2026-10-10 17:25:01.17067+03');
INSERT INTO public.measurement_params VALUES (64, 23, 152, 0, 200, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:48:55.210443+03');
INSERT INTO public.measurement_params VALUES (64, 23, 153, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:48:55.234677+03');
INSERT INTO public.measurement_params VALUES (64, 23, 154, 0, 18.45, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:48:55.234799+03');
INSERT INTO public.measurement_params VALUES (65, 25, 102, 0, 21.5, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689966+03');
INSERT INTO public.measurement_params VALUES (65, 25, 103, 0, 45, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689982+03');
INSERT INTO public.measurement_params VALUES (65, 25, 150, 0, 0.025, true, NULL, 230, NULL, NULL, 1, '2026-10-14 21:53:00.689089+03');
INSERT INTO public.measurement_params VALUES (65, 25, 155, 0, 0.0250, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.690032+03');
INSERT INTO public.measurement_params VALUES (65, 25, 158, 0, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.688937+03');
INSERT INTO public.measurement_params VALUES (65, 25, 159, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689866+03');
INSERT INTO public.measurement_params VALUES (65, 25, 159, 1, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689904+03');
INSERT INTO public.measurement_params VALUES (65, 25, 159, 2, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.68992+03');
INSERT INTO public.measurement_params VALUES (65, 25, 160, 0, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689931+03');
INSERT INTO public.measurement_params VALUES (65, 25, 160, 1, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689943+03');
INSERT INTO public.measurement_params VALUES (65, 25, 160, 2, 10.01, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689955+03');
INSERT INTO public.measurement_params VALUES (65, 25, 161, 0, 0.10, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.690074+03');
INSERT INTO public.measurement_params VALUES (65, 25, 162, 0, 3, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.69006+03');
INSERT INTO public.measurement_params VALUES (65, 25, 163, 0, 10.02, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.689995+03');
INSERT INTO public.measurement_params VALUES (65, 25, 163, 1, 10, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.690007+03');
INSERT INTO public.measurement_params VALUES (65, 25, 163, 2, 10.01, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:53:00.690018+03');
INSERT INTO public.measurement_params VALUES (66, 24, 153, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:56:08.005711+03');
INSERT INTO public.measurement_params VALUES (66, 24, 154, 0, 0.05, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:56:08.005948+03');
INSERT INTO public.measurement_params VALUES (66, 24, 156, 0, 0.05, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:56:08.005981+03');
INSERT INTO public.measurement_params VALUES (64, 23, 155, 0, 0.025, true, 19, NULL, NULL, NULL, 1, '2026-10-14 21:57:12.100693+03');
INSERT INTO public.measurement_params VALUES (64, 23, 156, 0, 0.05, true, 20, NULL, NULL, NULL, 1, '2026-10-14 21:57:12.1015+03');
INSERT INTO public.measurement_params VALUES (64, 23, 157, 0, 18.40, true, NULL, NULL, NULL, NULL, 1, '2026-10-14 21:57:12.101534+03');
INSERT INTO public.measurement_params VALUES (67, 8, 28, 0, 1205, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375405+02');
INSERT INTO public.measurement_params VALUES (67, 8, 29, 0, 234, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374909+02');
INSERT INTO public.measurement_params VALUES (67, 8, 30, 0, 4322, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374964+02');
INSERT INTO public.measurement_params VALUES (67, 8, 30, 1, 43, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374997+02');
INSERT INTO public.measurement_params VALUES (67, 8, 30, 2, 223, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375029+02');
INSERT INTO public.measurement_params VALUES (67, 8, 30, 3, 232, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375043+02');
INSERT INTO public.measurement_params VALUES (67, 8, 31, 0, 3454, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.37495+02');
INSERT INTO public.measurement_params VALUES (67, 8, 36, 0, 43, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375075+02');
INSERT INTO public.measurement_params VALUES (67, 8, 36, 1, 2345, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375087+02');
INSERT INTO public.measurement_params VALUES (67, 8, 36, 2, 432, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375123+02');
INSERT INTO public.measurement_params VALUES (67, 8, 36, 3, 232, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375156+02');
INSERT INTO public.measurement_params VALUES (67, 8, 37, 0, 1159873, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375417+02');
INSERT INTO public.measurement_params VALUES (67, 8, 37, 1, 8109694, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375451+02');
INSERT INTO public.measurement_params VALUES (67, 8, 37, 2, 1544313, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375484+02');
INSERT INTO public.measurement_params VALUES (67, 8, 37, 3, 855619, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375496+02');
INSERT INTO public.measurement_params VALUES (67, 8, 38, 0, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374627+02');
INSERT INTO public.measurement_params VALUES (67, 8, 39, 0, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375167+02');
INSERT INTO public.measurement_params VALUES (67, 8, 39, 1, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375202+02');
INSERT INTO public.measurement_params VALUES (67, 8, 39, 2, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375235+02');
INSERT INTO public.measurement_params VALUES (67, 8, 39, 3, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375247+02');
INSERT INTO public.measurement_params VALUES (67, 8, 40, 0, 1, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.37528+02');
INSERT INTO public.measurement_params VALUES (67, 8, 40, 1, 0, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375292+02');
INSERT INTO public.measurement_params VALUES (67, 8, 40, 2, 1, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375327+02');
INSERT INTO public.measurement_params VALUES (67, 8, 40, 3, 1, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.37536+02');
INSERT INTO public.measurement_params VALUES (67, 8, 41, 0, 1, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.363346+02');
INSERT INTO public.measurement_params VALUES (67, 8, 42, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375371+02');
INSERT INTO public.measurement_params VALUES (67, 8, 43, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.37553+02');
INSERT INTO public.measurement_params VALUES (67, 8, 43, 1, 1, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375541+02');
INSERT INTO public.measurement_params VALUES (67, 8, 43, 2, 0, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375574+02');
INSERT INTO public.measurement_params VALUES (67, 8, 43, 3, 0, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.375608+02');
INSERT INTO public.measurement_params VALUES (67, 8, 44, 0, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374756+02');
INSERT INTO public.measurement_params VALUES (67, 8, 45, 0, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374792+02');
INSERT INTO public.measurement_params VALUES (67, 8, 45, 1, 4, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.37483+02');
INSERT INTO public.measurement_params VALUES (67, 8, 45, 2, 2, false, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374842+02');
INSERT INTO public.measurement_params VALUES (67, 8, 45, 3, 5, true, NULL, NULL, NULL, NULL, 1, '2026-11-14 13:25:06.374875+02');
INSERT INTO public.measurement_params VALUES (68, 26, 50, 0, 785.4, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.705288+02');
INSERT INTO public.measurement_params VALUES (68, 26, 51, 0, 44.4, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.705307+02');
INSERT INTO public.measurement_params VALUES (68, 26, 52, 0, 2, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.70533+02');
INSERT INTO public.measurement_params VALUES (68, 26, 170, 0, 150.2, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.684589+02');
INSERT INTO public.measurement_params VALUES (68, 26, 170, 1, 149.8, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.705158+02');
INSERT INTO public.measurement_params VALUES (68, 26, 170, 2, 300.1, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.70525+02');
INSERT INTO public.measurement_params VALUES (68, 26, 170, 3, 299.9, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 17:56:35.70527+02');
INSERT INTO public.measurement_params VALUES (69, 27, 78, 0, 5015, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.144376+02');
INSERT INTO public.measurement_params VALUES (69, 27, 96, 0, 0.10, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165969+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165588+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 1, 250, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165712+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 2, 2000, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165735+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 3, 3500, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165752+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 4, 4510, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165767+02');
INSERT INTO public.measurement_params VALUES (69, 27, 171, 5, 5010, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165784+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 0, 0, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165808+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 1, 250, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165822+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 2, 1750, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165836+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 3, 1500, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165852+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 4, 1010, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165866+02');
INSERT INTO public.measurement_params VALUES (69, 27, 172, 5, 500, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165879+02');
INSERT INTO public.measurement_params VALUES (69, 27, 173, 0, 100, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165892+02');
INSERT INTO public.measurement_params VALUES (69, 27, 173, 1, 95, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.16591+02');
INSERT INTO public.measurement_params VALUES (69, 27, 173, 2, 60, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165928+02');
INSERT INTO public.measurement_params VALUES (69, 27, 173, 3, 30, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165941+02');
INSERT INTO public.measurement_params VALUES (69, 27, 173, 4, 10.1, true, NULL, NULL, NULL, NULL, 1, '2026-12-18 23:23:29.165955+02');


--
-- Data for Name: measurement_reagent_lots; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurement_reagent_lots VALUES (59, 82);
INSERT INTO public.measurement_reagent_lots VALUES (59, 87);
INSERT INTO public.measurement_reagent_lots VALUES (59, 92);
INSERT INTO public.measurement_reagent_lots VALUES (59, 97);
INSERT INTO public.measurement_reagent_lots VALUES (60, 77);
INSERT INTO public.measurement_reagent_lots VALUES (60, 82);
INSERT INTO public.measurement_reagent_lots VALUES (60, 87);
INSERT INTO public.measurement_reagent_lots VALUES (60, 92);
INSERT INTO public.measurement_reagent_lots VALUES (60, 122);
INSERT INTO public.measurement_reagent_lots VALUES (60, 133);
INSERT INTO public.measurement_reagent_lots VALUES (60, 138);
INSERT INTO public.measurement_reagent_lots VALUES (61, 77);
INSERT INTO public.measurement_reagent_lots VALUES (61, 102);
INSERT INTO public.measurement_reagent_lots VALUES (61, 107);
INSERT INTO public.measurement_reagent_lots VALUES (61, 112);
INSERT INTO public.measurement_reagent_lots VALUES (61, 117);
INSERT INTO public.measurement_reagent_lots VALUES (62, 82);
INSERT INTO public.measurement_reagent_lots VALUES (62, 87);
INSERT INTO public.measurement_reagent_lots VALUES (62, 92);
INSERT INTO public.measurement_reagent_lots VALUES (62, 97);
INSERT INTO public.measurement_reagent_lots VALUES (63, 77);
INSERT INTO public.measurement_reagent_lots VALUES (63, 102);
INSERT INTO public.measurement_reagent_lots VALUES (63, 107);
INSERT INTO public.measurement_reagent_lots VALUES (63, 112);
INSERT INTO public.measurement_reagent_lots VALUES (63, 117);
INSERT INTO public.measurement_reagent_lots VALUES (64, 87);
INSERT INTO public.measurement_reagent_lots VALUES (64, 180);
INSERT INTO public.measurement_reagent_lots VALUES (64, 190);
INSERT INTO public.measurement_reagent_lots VALUES (64, 210);
INSERT INTO public.measurement_reagent_lots VALUES (64, 220);
INSERT INTO public.measurement_reagent_lots VALUES (65, 87);
INSERT INTO public.measurement_reagent_lots VALUES (65, 210);
INSERT INTO public.measurement_reagent_lots VALUES (65, 220);
INSERT INTO public.measurement_reagent_lots VALUES (65, 230);
INSERT INTO public.measurement_reagent_lots VALUES (65, 240);
INSERT INTO public.measurement_reagent_lots VALUES (66, 210);
INSERT INTO public.measurement_reagent_lots VALUES (66, 250);
INSERT INTO public.measurement_reagent_lots VALUES (64, 250);


--
-- Data for Name: measurement_sop_versions; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurement_sop_versions VALUES (59, 121);
INSERT INTO public.measurement_sop_versions VALUES (59, 124);
INSERT INTO public.measurement_sop_versions VALUES (60, 124);
INSERT INTO public.measurement_sop_versions VALUES (60, 125);
INSERT INTO public.measurement_sop_versions VALUES (60, 139);
INSERT INTO public.measurement_sop_versions VALUES (61, 120);
INSERT INTO public.measurement_sop_versions VALUES (61, 124);
INSERT INTO public.measurement_sop_versions VALUES (61, 125);
INSERT INTO public.measurement_sop_versions VALUES (62, 120);
INSERT INTO public.measurement_sop_versions VALUES (62, 121);
INSERT INTO public.measurement_sop_versions VALUES (62, 124);
INSERT INTO public.measurement_sop_versions VALUES (63, 120);
INSERT INTO public.measurement_sop_versions VALUES (63, 124);
INSERT INTO public.measurement_sop_versions VALUES (63, 125);
INSERT INTO public.measurement_sop_versions VALUES (65, 124);
INSERT INTO public.measurement_sop_versions VALUES (67, 10);
INSERT INTO public.measurement_sop_versions VALUES (67, 12);
INSERT INTO public.measurement_sop_versions VALUES (67, 24);
INSERT INTO public.measurement_sop_versions VALUES (68, 40);
INSERT INTO public.measurement_sop_versions VALUES (69, 108);


--
-- Data for Name: measurement_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurement_tests VALUES (2, 2, 0, 212, 'trt', NULL, NULL, 1, '2026-09-28 19:58:55.34407+03');
INSERT INTO public.measurement_tests VALUES (4, 2, 0, 455645, 'dfg', NULL, NULL, 1, '2026-09-28 19:58:55.344284+03');
INSERT INTO public.measurement_tests VALUES (10, 4, 0, 123, '***', NULL, NULL, 1, '2026-09-28 19:58:55.344286+03');
INSERT INTO public.measurement_tests VALUES (11, 1, 0, 21321, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344287+03');
INSERT INTO public.measurement_tests VALUES (14, 1, 0, 434, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344287+03');
INSERT INTO public.measurement_tests VALUES (16, 1, 0, 5467, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344288+03');
INSERT INTO public.measurement_tests VALUES (19, 1, 0, 156, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344289+03');
INSERT INTO public.measurement_tests VALUES (23, 2, 0, 24, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344289+03');
INSERT INTO public.measurement_tests VALUES (24, 1, 0, 54, '*', NULL, NULL, 1, '2026-09-28 19:58:55.34429+03');
INSERT INTO public.measurement_tests VALUES (26, 1, 0, 185, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344291+03');
INSERT INTO public.measurement_tests VALUES (30, 1, 0, 123, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344291+03');
INSERT INTO public.measurement_tests VALUES (36, 1, 0, 5675, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344292+03');
INSERT INTO public.measurement_tests VALUES (26, 3, 0, 3453, '/*', NULL, NULL, 1, '2026-09-28 19:58:55.344292+03');
INSERT INTO public.measurement_tests VALUES (38, 1, 0, 64564, '**', NULL, NULL, 1, '2026-09-28 19:58:55.344293+03');
INSERT INTO public.measurement_tests VALUES (38, 3, 0, 4564, '/**', NULL, NULL, 1, '2026-09-28 19:58:55.344294+03');
INSERT INTO public.measurement_tests VALUES (39, 3, 0, 150, '*', NULL, NULL, 1, '2026-09-28 19:58:55.344294+03');
INSERT INTO public.measurement_tests VALUES (39, 4, 0, 600.5, '**', NULL, NULL, 1, '2026-09-28 19:58:55.344295+03');
INSERT INTO public.measurement_tests VALUES (46, 3, 0, 454.34, '[2]', NULL, NULL, 1, '2026-09-28 19:58:55.344295+03');
INSERT INTO public.measurement_tests VALUES (46, 37, 0, 111, '[6]', NULL, NULL, 1, '2026-09-28 19:58:55.344296+03');
INSERT INTO public.measurement_tests VALUES (46, 37, 1, 333, '[6]', NULL, NULL, 1, '2026-09-28 19:58:55.344296+03');
INSERT INTO public.measurement_tests VALUES (46, 37, 2, 444, '[6]', NULL, NULL, 1, '2026-09-28 19:58:55.344297+03');
INSERT INTO public.measurement_tests VALUES (46, 38, 0, 3, '[5]', NULL, NULL, 1, '2026-09-28 19:58:55.344298+03');
INSERT INTO public.measurement_tests VALUES (46, 41, 0, 1, '[4]', NULL, NULL, 1, '2026-09-28 19:58:55.344298+03');
INSERT INTO public.measurement_tests VALUES (46, 28, 0, 75.5, '**', NULL, NULL, 1, '2026-09-28 19:58:55.344299+03');
INSERT INTO public.measurement_tests VALUES (47, 28, 0, 252.4, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344299+03');
INSERT INTO public.measurement_tests VALUES (47, 37, 0, 222, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3443+03');
INSERT INTO public.measurement_tests VALUES (47, 37, 1, 333, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.3443+03');
INSERT INTO public.measurement_tests VALUES (47, 38, 0, 3, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344301+03');
INSERT INTO public.measurement_tests VALUES (48, 38, 0, 2, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344302+03');
INSERT INTO public.measurement_tests VALUES (48, 37, 0, 333, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344302+03');
INSERT INTO public.measurement_tests VALUES (48, 37, 1, 444, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344303+03');
INSERT INTO public.measurement_tests VALUES (48, 28, 0, 192.6, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344303+03');
INSERT INTO public.measurement_tests VALUES (49, 3, 0, 862.4, NULL, NULL, NULL, 1, '2026-09-28 19:58:55.344304+03');


--
-- Data for Name: measurements; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (1, 2, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474395+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (3, 2, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474658+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (29, 1, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.47466+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (35, 10, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474661+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (36, 2, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474661+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (37, 2, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474662+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (38, 11, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474662+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (39, 20, NULL, NULL, true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474663+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (43, 20, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474663+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (44, 20, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474664+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (45, 20, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474664+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (49, 22, NULL, NULL, true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474665+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (52, 11, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474665+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (53, 11, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474666+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (5, 2, 1, 'quis nobis qui sit', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474666+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (8, 2, 2, 'libero dicta in culpa nihil ', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474667+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (9, 2, 3, '- Architecto nulla voluptas pariatur quam ex velit quaerat debitis a at.
- Laborum voluptates enim libero soluta.
- Minus harum harum non qui blanditiis itaque quaerat doloremque numquam at sed officia.', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474668+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (11, 6, NULL, 'iure vero tenetur eaque iusto ea exercitationem', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474669+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (12, 6, 1, 'commodi porro quos', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.47467+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (13, 6, 2, 'veritatis autem tempora velit', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.47467+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (14, 1, NULL, 'aut voluptatem odit quaerat perspiciatis quia', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474671+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (15, 1, 3, 'quam aliquid molestiae odio vero', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474672+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (16, 3, NULL, ' et assumenda debitis dolor aliquid', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474672+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (17, 3, 1, ' dolore repellendus hic possimus maiores ', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474673+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (18, 2, 3, ' ducimus', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474673+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (19, 8, NULL, 'iure officiis laboriosam praesentium fuga amet at', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474676+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (20, 8, 2, ' explicabo repudiandae', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474677+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (21, 8, 3, ' error sunt enim ipsa temporibus', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474677+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (22, 8, 1, 'assumenda facilis facere quidem', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474678+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (23, 3, NULL, 'quasi dolore assumenda quod illum quis', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474678+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (24, 8, NULL, 'dignissimos in explicabo itaque quos
nostrum id porro accusantium', true, false, NULL, NULL, false, NULL, 8, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474679+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (25, 8, 1, 'ab quia mollitia reiciendis et', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474679+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (26, 11, NULL, 'eum sed repellendus harum magni', true, true, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.47468+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (2, 2, NULL, 'ea quae rem vero 
nam minus totam ', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474681+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (4, 2, NULL, 'Reprehenderit quos voluptas voluptatibus hic.
Qui fuga enim.
Voluptate ducimus nobis.
', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474681+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (7, 2, 1, ' velit iste totam', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474682+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (27, 11, 3, 'quaerat reiciendis nam aspernatur ab', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474682+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (28, 11, 2, 'reprehenderit quo nihil iure similique porro', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474683+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (31, 3, 2, 'minus ipsa minus eos eos', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474684+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (41, 20, 7, 'id eligendi ad excepturi quae quis', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474684+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (42, 20, 7, '- Non impedit quod totam veritatis cupiditate
- Eum expedita exercitationem ipsam quisquam consequuntur laboriosam dicta.', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474685+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (46, 20, NULL, '- Provident ducimus dolorem aperiam qui perferendis necessitatibus.
- Nam ad id cumque tempora repellat commodi.
- Libero quos iure mollitia ducimus.', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474685+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (47, 21, NULL, 'repellat fuga unde facilis ab similique', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474686+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (48, 22, NULL, 'libero eaque repellendus iste', true, true, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474687+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (50, 22, 7, 'nobis harum sequi', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474687+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (51, 22, 7, 'dicta porro expedita commodi', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474688+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (10, 2, NULL, 'Sint accusamus consectetur a exercitationem.
Adipisci optio nostrum quam.', true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474688+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (6, 2, 1, 'vitae aspernatur eligendi', true, true, 1, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474689+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (30, 1, NULL, NULL, true, false, NULL, NULL, false, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.47469+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (54, 23, 10, 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', true, true, 1, NULL, true, NULL, 1, '2026-07-06 19:36:43.104787+03', 1, '2026-08-27 19:38:52.474691+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (55, 24, 11, '- Error numquam dicta cum.
- Veritatis itaque quis soluta labore tenetur.
- Commodi ratione vero dicta maxime.', true, true, 1, NULL, true, NULL, 1, '2026-07-07 19:59:50.502542+03', 1, '2026-08-27 19:38:52.474692+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (40, 20, 7, 'Error numquam dicta cum.
Veritatis itaque quis soluta labore tenetur.
Commodi ratione vero dicta maxime.', true, false, NULL, NULL, true, NULL, 1, '2025-12-13 18:17:42.218999+02', 1, '2026-08-27 19:38:52.474693+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (56, 25, 12, '- Error numquam dicta cum.
- Veritatis itaque quis soluta labore tenetur.
- Commodi ratione vero dicta maxime.
', true, true, 1, NULL, true, NULL, 1, '2026-07-09 18:56:38.708763+03', 1, '2026-08-27 19:38:52.474694+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (57, 26, 13, '- Error numquam dicta cum.
- Veritatis itaque quis soluta labore tenetur.
- Commodi ratione vero dicta maxime.
', true, true, 1, NULL, true, NULL, 1, '2026-07-11 23:05:15.65936+03', 1, '2026-08-27 19:38:52.474694+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (58, 27, 14, '- Error numquam dicta cum.
- Veritatis itaque quis soluta labore tenetur.
- Commodi ratione vero dicta maxime.
', true, true, 1, NULL, true, NULL, 1, '2026-07-17 21:59:09.149834+03', 1, '2026-08-27 19:38:52.474695+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (59, 28, 15, NULL, true, true, 1, NULL, true, NULL, 1, '2026-09-15 21:17:24.325603+03', 1, '2026-09-15 21:17:24.225516+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (60, 29, 16, NULL, true, true, 1, NULL, true, NULL, 1, '2026-09-16 22:35:49.416688+03', 1, '2026-09-16 22:35:49.343915+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (61, 30, 17, NULL, true, true, 1, NULL, true, NULL, 1, '2026-09-17 15:38:02.838647+03', 1, '2026-09-17 15:38:02.726919+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (62, 31, 21, NULL, true, true, 1, '2026-10-10 16:33:18.647377+03', true, '2026-10-10 16:33:41.9005+03', 1, '2026-10-10 16:32:31.563636+03', 1, '2026-10-10 16:32:31.488673+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (63, 32, 22, NULL, true, true, 1, '2026-10-10 17:45:06.748752+03', true, '2026-10-10 17:45:24.244535+03', 1, '2026-10-10 17:45:02.485327+03', 1, '2026-10-10 17:25:01.066463+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (65, 34, 25, NULL, true, true, 1, '2026-10-14 21:54:03.199376+03', true, '2026-10-14 21:54:39.562852+03', 1, '2026-10-14 21:53:00.644402+03', 1, '2026-10-14 21:53:00.573494+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (66, 35, 24, NULL, true, true, 1, '2026-10-14 21:56:23.216705+03', true, '2026-10-14 21:56:38.746629+03', 1, '2026-10-14 21:56:07.987649+03', 1, '2026-10-14 21:56:07.965565+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (64, 33, 23, NULL, true, true, 1, '2026-10-14 21:57:16.9474+03', true, '2026-10-14 21:58:05.452973+03', 1, '2026-10-14 21:57:12.063199+03', 1, '2026-10-14 21:48:55.027999+03');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (67, 20, 8, NULL, true, false, NULL, NULL, false, NULL, 1, '2026-11-14 13:25:06.253649+02', 1, '2026-11-14 13:25:06.079415+02');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (68, 36, 26, NULL, true, true, 1, '2026-12-18 17:57:28.198966+02', true, '2026-12-18 17:58:39.629872+02', 1, '2026-12-18 17:56:35.630776+02', 1, '2026-12-18 17:56:35.546091+02');
INSERT INTO public.measurements OVERRIDING SYSTEM VALUE VALUES (69, 37, 27, NULL, true, true, 1, '2026-12-18 23:23:37.786211+02', true, '2026-12-18 23:49:23.20312+02', 1, '2026-12-18 23:23:29.033123+02', 1, '2026-12-18 23:23:28.931197+02');


--
-- Data for Name: norms; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (1, 'Norm A', 'Description Norm A', '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (2, 'Norm B', 'Description Norm B', '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (3, 'Norm C', 'Description Norm C', '2025-12-13 18:17:42.218999+02', true, '2026-01-23 22:44:28.171813+02', 'Some explanations ...');
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (4, 'Norm D', 'Description Norm D', '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (6, 'ASTM C42', 'Standard for concrete cores', '2026-07-06 15:05:04.214306+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (5, 'ASTM C39', 'Standard for molded cylinders', '2026-07-06 15:04:48.662185+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (7, 'EPA Method 160.2', 'WASTEWATER EFFLUENT ANALYSIS (Total Suspended Solids - TSS)', '2026-07-07 17:34:06.275007+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (8, 'USP <731> / EP 2.2.32', 'Harmonized Loss on Drying (LOD)', '2026-07-09 15:11:56.803047+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (9, 'ASTM D3549', 'Thickness', '2026-07-11 18:50:10.475241+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (10, 'AASHTO T 166', 'Bulk Specific Gravity of Compacted HMA', '2026-07-11 18:50:32.53821+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (11, 'ASTM C136', 'Gradation of Fine and Coarse Aggregates', '2026-07-17 09:27:59.605043+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (12, 'AASHTO T 27', 'Gradation of Fine and Coarse Aggregates', '2026-07-17 09:28:24.246464+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (14, 'ISO/IEC 17025:2017', 'General requirements for the competence of testing and calibration laboratories', '2026-01-10 10:00:00+02', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (13, 'ISO 6060:1989', 'Water quality - Determination of chemical oxygen demand (Closed reflux, titrimetric method)', '2026-01-10 10:00:00+02', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (15, 'EPA Method 200.7', 'U.S. EPA Method 200.7 is an analytical procedure used to determine dissolved and total recoverable metals and trace elements in drinking water, surface water, wastewater, solids, and biosolids using Inductively Coupled Plasma-Atomic Emission Spectrometry (ICP-AES), also known as ICP-OES', '2026-10-10 11:37:32.74611+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (16, 'ISO 5813:1983', 'International standard specifying a modified iodometric Winkler procedure for determining dissolved oxygen in water.', '2026-10-14 11:37:26.466606+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (17, 'Method 4500-O C', 'Standard Methods for the Examination of Water and Wastewater', '2026-10-14 16:56:54.932802+03', false, NULL, NULL);
INSERT INTO public.norms OVERRIDING SYSTEM VALUE VALUES (18, 'EN ISO 6878:2004', 'Water quality - Determination of phosphorus - Ammonium molybdate spectrometric method.', '2026-11-19 15:25:37.417171+02', false, NULL, NULL);


--
-- Data for Name: reagent_lot_statuses; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_lot_statuses VALUES (1, 'Quarantined');
INSERT INTO public.reagent_lot_statuses VALUES (2, 'Active');
INSERT INTO public.reagent_lot_statuses VALUES (3, 'Expired');
INSERT INTO public.reagent_lot_statuses VALUES (4, 'Depleted');


--
-- Data for Name: reagent_lots; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_lots VALUES (113, false, NULL, 1, 1000.00, NULL, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (114, false, NULL, 1, 1000.00, NULL, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (115, false, NULL, 1, 1000.00, NULL, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (116, false, NULL, 1, 1000.00, NULL, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (112, false, NULL, 2, 1000.00, NULL, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (128, false, NULL, 1, 2500.0, 4, '2028-09-11');
INSERT INTO public.reagent_lots VALUES (129, false, NULL, 1, 2500.0, 4, '2028-09-12');
INSERT INTO public.reagent_lots VALUES (130, false, NULL, 1, 2500.0, 4, '2028-09-13');
INSERT INTO public.reagent_lots VALUES (131, false, NULL, 1, 2500.0, 4, '2028-09-14');
INSERT INTO public.reagent_lots VALUES (132, false, NULL, 1, 2500.0, 4, '2028-09-15');
INSERT INTO public.reagent_lots VALUES (134, false, NULL, 1, 500.0, 2, '2028-09-12');
INSERT INTO public.reagent_lots VALUES (135, false, NULL, 1, 500.0, 2, '2028-09-13');
INSERT INTO public.reagent_lots VALUES (136, false, NULL, 1, 500.0, 2, '2028-09-14');
INSERT INTO public.reagent_lots VALUES (137, false, NULL, 1, 500.0, 2, '2028-09-15');
INSERT INTO public.reagent_lots VALUES (101, false, NULL, 1, 1000.00, 3, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (100, false, NULL, 1, 1000.00, 3, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (99, false, NULL, 1, 1000.00, 3, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (98, false, NULL, 1, 1000.00, 3, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (97, false, NULL, 2, 1000.00, 3, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (91, false, NULL, 1, 1000.00, 4, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (90, false, NULL, 1, 1000.00, 4, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (89, false, NULL, 1, 1000.00, 4, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (88, false, NULL, 1, 1000.00, 4, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (87, false, NULL, 2, 1000.00, 4, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (121, false, NULL, 1, 1000.00, 3, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (120, false, NULL, 1, 1000.00, 3, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (119, false, NULL, 1, 1000.00, 3, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (118, false, NULL, 1, 1000.00, 3, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (117, false, NULL, 2, 1000.00, 3, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (86, false, NULL, 1, 1000.00, 2, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (85, false, NULL, 1, 1000.00, 2, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (84, false, NULL, 1, 1000.00, 2, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (82, false, NULL, 2, 1000.00, 2, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (83, false, NULL, 1, 1000.00, 2, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (126, false, NULL, 1, 500.00, 2, '2029-02-25');
INSERT INTO public.reagent_lots VALUES (125, false, NULL, 1, 500.00, 2, '2028-08-29');
INSERT INTO public.reagent_lots VALUES (124, false, NULL, 1, 500.00, 2, '2028-03-02');
INSERT INTO public.reagent_lots VALUES (123, false, NULL, 1, 500.00, 2, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (122, false, NULL, 2, 500.00, 2, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (111, false, NULL, 1, 1000.00, 4, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (110, false, NULL, 1, 1000.00, 4, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (109, false, NULL, 1, 1000.00, 4, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (108, false, NULL, 1, 1000.00, 4, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (107, false, NULL, 2, 1000.00, 4, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (106, false, NULL, 1, 1000.00, 4, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (105, false, NULL, 1, 1000.00, 4, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (104, false, NULL, 1, 1000.00, 4, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (103, false, NULL, 1, 1000.00, 4, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (102, false, NULL, 2, 1000.00, 4, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (81, false, NULL, 1, 1000.00, 4, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (80, false, NULL, 1, 1000.00, 4, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (79, false, NULL, 1, 1000.00, 4, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (78, false, NULL, 1, 1000.00, 4, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (77, false, NULL, 2, 1000.00, 4, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (96, false, NULL, 1, 1000.00, 4, '2027-12-03');
INSERT INTO public.reagent_lots VALUES (95, false, NULL, 1, 1000.00, 4, '2027-09-04');
INSERT INTO public.reagent_lots VALUES (94, false, NULL, 1, 1000.00, 4, '2027-06-06');
INSERT INTO public.reagent_lots VALUES (93, false, NULL, 1, 1000.00, 4, '2027-03-08');
INSERT INTO public.reagent_lots VALUES (92, false, NULL, 2, 1000.00, 4, '2026-12-08');
INSERT INTO public.reagent_lots VALUES (133, false, NULL, 2, 500.0, 2, '2028-09-11');
INSERT INTO public.reagent_lots VALUES (139, true, 1, 1, 10.0, 3, '2027-09-21');
INSERT INTO public.reagent_lots VALUES (140, true, 1, 1, 10.0, 3, '2027-06-20');
INSERT INTO public.reagent_lots VALUES (141, true, 1, 1, 10.0, 3, '2027-03-19');
INSERT INTO public.reagent_lots VALUES (138, true, 1, 2, 10.0, 3, '2026-12-22');
INSERT INTO public.reagent_lots VALUES (142, true, 1, 1, 10.0, 3, '2027-12-18');
INSERT INTO public.reagent_lots VALUES (145, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (146, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (147, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (148, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (149, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (150, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (151, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (152, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (153, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (154, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (155, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (156, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (157, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (158, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (159, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (160, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (161, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (162, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (163, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (164, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (165, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (166, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (167, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (168, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (169, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (170, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (171, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (172, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (173, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (174, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (175, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (176, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (177, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (178, false, 2, 1, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (180, false, NULL, 2, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (181, false, NULL, 1, 1000.0, 4, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (144, false, 2, 2, 500.0, 4, '2027-10-10');
INSERT INTO public.reagent_lots VALUES (185, false, NULL, 2, 500.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (190, false, NULL, 2, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (195, false, NULL, 2, 1000.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (200, false, NULL, 2, 500.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (205, false, NULL, 2, 100.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (210, false, NULL, 2, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (211, false, NULL, 2, 1000.0, 4, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (215, false, NULL, 2, 500.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (216, false, NULL, 2, 500.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (220, false, NULL, 2, 500.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (225, false, NULL, 2, 250.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (230, false, NULL, 2, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (231, false, NULL, 2, 1000.0, 4, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (235, false, NULL, 2, 100.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (236, false, NULL, 2, 100.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (240, false, NULL, 2, 500.0, 2, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (245, true, 10, 2, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (239, false, NULL, 1, 100.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (238, false, NULL, 1, 100.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (234, false, NULL, 1, 1000.0, 4, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (233, false, NULL, 1, 1000.0, 4, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (214, false, NULL, 1, 1000.0, 4, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (213, false, NULL, 1, 1000.0, 4, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (212, false, NULL, 1, 1000.0, 4, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (219, false, NULL, 1, 500.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (218, false, NULL, 1, 500.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (217, false, NULL, 1, 500.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (237, false, NULL, 1, 100.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (232, false, NULL, 1, 1000.0, 4, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (250, true, 1, 2, 1000, 4, '2027-01-31');
INSERT INTO public.reagent_lots VALUES (194, false, NULL, 1, 1000.0, 4, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (193, false, NULL, 1, 1000.0, 4, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (192, false, NULL, 1, 1000.0, 4, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (191, false, NULL, 1, 1000.0, 4, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (189, false, NULL, 1, 500.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (188, false, NULL, 1, 500.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (187, false, NULL, 1, 500.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (186, false, NULL, 1, 500.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (184, false, NULL, 1, 1000.0, 4, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (183, false, NULL, 1, 1000.0, 4, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (182, false, NULL, 1, 1000.0, 4, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (249, true, 10, 1, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (248, true, 10, 1, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (247, true, 10, 1, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (246, true, 10, 1, 1000.0, 4, '2027-04-11');
INSERT INTO public.reagent_lots VALUES (244, false, NULL, 1, 500.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (243, false, NULL, 1, 500.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (242, false, NULL, 1, 500.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (241, false, NULL, 1, 500.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (209, false, NULL, 1, 100.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (208, false, NULL, 1, 100.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (207, false, NULL, 1, 100.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (206, false, NULL, 1, 100.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (199, false, NULL, 1, 1000.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (198, false, NULL, 1, 1000.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (197, false, NULL, 1, 1000.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (196, false, NULL, 1, 1000.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (204, false, NULL, 1, 500.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (203, false, NULL, 1, 500.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (202, false, NULL, 1, 500.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (201, false, NULL, 1, 500.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (224, false, NULL, 1, 500.0, 4, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (223, false, NULL, 1, 500.0, 4, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (222, false, NULL, 1, 500.0, 4, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (221, false, NULL, 1, 500.0, 4, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (229, false, NULL, 1, 250.0, 2, '2029-03-31');
INSERT INTO public.reagent_lots VALUES (228, false, NULL, 1, 250.0, 2, '2028-10-02');
INSERT INTO public.reagent_lots VALUES (227, false, NULL, 1, 250.0, 2, '2028-04-05');
INSERT INTO public.reagent_lots VALUES (226, false, NULL, 1, 250.0, 2, '2027-10-08');
INSERT INTO public.reagent_lots VALUES (352, false, NULL, 2, 250.000, 2, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (353, false, NULL, 2, 212.500, 2, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (354, false, NULL, 1, 250.000, 2, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (355, false, NULL, 3, 62.500, 2, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (356, false, NULL, 4, 0.000, 2, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (357, false, NULL, 2, 500.000, 2, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (358, false, NULL, 2, 425.000, 2, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (359, false, NULL, 1, 500.000, 2, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (360, false, NULL, 3, 125.000, 2, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (361, false, NULL, 4, 0.000, 2, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (362, false, NULL, 2, 500.000, 2, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (363, false, NULL, 2, 425.000, 2, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (364, false, NULL, 1, 500.000, 2, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (365, false, NULL, 3, 125.000, 2, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (366, false, NULL, 4, 0.000, 2, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (367, false, NULL, 2, 250.000, 2, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (368, false, NULL, 2, 212.500, 2, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (369, false, NULL, 1, 250.000, 2, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (370, false, NULL, 3, 62.500, 2, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (371, false, NULL, 4, 0.000, 2, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (372, false, NULL, 2, 500.000, 2, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (373, false, NULL, 2, 425.000, 2, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (374, false, NULL, 1, 500.000, 2, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (375, false, NULL, 3, 125.000, 2, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (376, false, NULL, 4, 0.000, 2, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (377, false, NULL, 2, 500.000, 4, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (378, false, NULL, 2, 425.000, 4, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (379, false, NULL, 1, 500.000, 4, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (380, false, NULL, 3, 125.000, 4, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (381, false, NULL, 4, 0.000, 4, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (382, false, NULL, 2, 500.000, 4, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (383, false, NULL, 2, 425.000, 4, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (384, false, NULL, 1, 500.000, 4, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (385, false, NULL, 3, 125.000, 4, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (386, false, NULL, 4, 0.000, 4, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (387, false, NULL, 2, 250.000, 4, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (388, false, NULL, 2, 212.500, 4, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (389, false, NULL, 1, 250.000, 4, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (390, false, NULL, 3, 62.500, 4, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (391, false, NULL, 4, 0.000, 4, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (392, false, NULL, 2, 500.000, 4, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (393, false, NULL, 2, 425.000, 4, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (394, false, NULL, 1, 500.000, 4, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (395, false, NULL, 3, 125.000, 4, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (396, false, NULL, 4, 0.000, 4, '2026-08-31');
INSERT INTO public.reagent_lots VALUES (397, false, NULL, 2, 500.000, 4, '2028-06-30');
INSERT INTO public.reagent_lots VALUES (398, false, NULL, 2, 425.000, 4, '2028-12-31');
INSERT INTO public.reagent_lots VALUES (399, false, NULL, 1, 500.000, 4, '2029-06-30');
INSERT INTO public.reagent_lots VALUES (400, false, NULL, 3, 125.000, 4, '2026-03-31');
INSERT INTO public.reagent_lots VALUES (401, false, NULL, 4, 0.000, 4, '2026-08-31');


--
-- Data for Name: reagent_production_lots; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_production_lots VALUES (142, 97);
INSERT INTO public.reagent_production_lots VALUES (141, 97);
INSERT INTO public.reagent_production_lots VALUES (140, 97);
INSERT INTO public.reagent_production_lots VALUES (139, 97);
INSERT INTO public.reagent_production_lots VALUES (138, 97);
INSERT INTO public.reagent_production_lots VALUES (245, 185);
INSERT INTO public.reagent_production_lots VALUES (246, 186);
INSERT INTO public.reagent_production_lots VALUES (247, 187);
INSERT INTO public.reagent_production_lots VALUES (248, 188);
INSERT INTO public.reagent_production_lots VALUES (249, 189);
INSERT INTO public.reagent_production_lots VALUES (250, 117);


--
-- Data for Name: reagent_supplier_lot_cert_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (154, 148, 1000.0, 1.50, 2.0, 'NIST SRM 3167a Traceable Yttrium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (155, 148, 1000.0, 1.50, 2.0, 'NIST SRM 3167a Traceable Yttrium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (156, 148, 1000.0, 1.50, 2.0, 'NIST SRM 3167a Traceable Yttrium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (157, 148, 1000.0, 1.50, 2.0, 'NIST SRM 3167a Traceable Yttrium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (158, 148, 1000.0, 1.50, 2.0, 'NIST SRM 3167a Traceable Yttrium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (159, 144, 100.0, 0.25, 2.0, 'NIST SRM 3108 Traceable Cadmium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (160, 144, 100.0, 0.25, 2.0, 'NIST SRM 3108 Traceable Cadmium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (161, 144, 100.0, 0.25, 2.0, 'NIST SRM 3108 Traceable Cadmium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (162, 144, 100.0, 0.25, 2.0, 'NIST SRM 3108 Traceable Cadmium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (163, 144, 100.0, 0.25, 2.0, 'NIST SRM 3108 Traceable Cadmium Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (164, 145, 100.0, 0.20, 2.0, 'NIST SRM 3114 Traceable Copper Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (165, 145, 100.0, 0.20, 2.0, 'NIST SRM 3114 Traceable Copper Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (166, 145, 100.0, 0.20, 2.0, 'NIST SRM 3114 Traceable Copper Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (167, 145, 100.0, 0.20, 2.0, 'NIST SRM 3114 Traceable Copper Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (168, 145, 100.0, 0.20, 2.0, 'NIST SRM 3114 Traceable Copper Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (169, 146, 100.0, 0.30, 2.0, 'NIST SRM 3128 Traceable Lead Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (170, 146, 100.0, 0.30, 2.0, 'NIST SRM 3128 Traceable Lead Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (171, 146, 100.0, 0.30, 2.0, 'NIST SRM 3128 Traceable Lead Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (172, 146, 100.0, 0.30, 2.0, 'NIST SRM 3128 Traceable Lead Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (173, 146, 100.0, 0.30, 2.0, 'NIST SRM 3128 Traceable Lead Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (174, 147, 100.0, 0.22, 2.0, 'NIST SRM 3168a Traceable Zinc Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (175, 147, 100.0, 0.22, 2.0, 'NIST SRM 3168a Traceable Zinc Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (176, 147, 100.0, 0.22, 2.0, 'NIST SRM 3168a Traceable Zinc Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (177, 147, 100.0, 0.22, 2.0, 'NIST SRM 3168a Traceable Zinc Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (178, 147, 100.0, 0.22, 2.0, 'NIST SRM 3168a Traceable Zinc Standard Solution');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (230, 150, 0.0250, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (231, 150, 0.0250, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (232, 150, 0.0250, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (233, 150, 0.0250, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (234, 150, 0.0250, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (235, 151, 99.92, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (236, 151, 99.92, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (237, 151, 99.92, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (238, 151, 99.92, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');
INSERT INTO public.reagent_supplier_lot_cert_tests VALUES (239, 151, 99.92, 0.0005, 2.0, 'Metrological traceability established via NIST SRM 136 / ISO/IEC 17025 accredited calibration');


--
-- Data for Name: reagent_supplier_lots; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_supplier_lots VALUES (126, 1, 'CAT-FAS-500G', 'MFG-FAS-2026-05', 'COA-RL-RAW-FAS-005', 'Ferrous Ammonium Sulfate Hexahydrate Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (125, 1, 'CAT-FAS-500G', 'MFG-FAS-2026-04', 'COA-RL-RAW-FAS-004', 'Ferrous Ammonium Sulfate Hexahydrate Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (124, 1, 'CAT-FAS-500G', 'MFG-FAS-2026-03', 'COA-RL-RAW-FAS-003', 'Ferrous Ammonium Sulfate Hexahydrate Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (123, 1, 'CAT-FAS-500G', 'MFG-FAS-2026-02', 'COA-RL-RAW-FAS-002', 'Ferrous Ammonium Sulfate Hexahydrate Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (122, 1, 'CAT-FAS-500G', 'MFG-FAS-2026-01', 'COA-RL-RAW-FAS-001', 'Ferrous Ammonium Sulfate Hexahydrate Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (86, 2, 'CAT-PDC-105', 'MFG-PDC01-2026-05', 'CoA-PDC01-2026-05.pdf', 'Potassium Dichromate Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (85, 2, 'CAT-PDC-104', 'MFG-PDC01-2026-04', 'CoA-PDC01-2026-04.pdf', 'Potassium Dichromate Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (84, 2, 'CAT-PDC-103', 'MFG-PDC01-2026-03', 'CoA-PDC01-2026-03.pdf', 'Potassium Dichromate Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (83, 2, 'CAT-PDC-102', 'MFG-PDC01-2026-02', 'CoA-PDC01-2026-02.pdf', 'Potassium Dichromate Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (82, 2, 'CAT-PDC-101', 'MFG-PDC01-2026-01', 'CoA-PDC01-2026-01.pdf', 'Potassium Dichromate Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (121, 3, 'CAT-COD05', 'MFG-LOT-202605', 'COA-RL-COD-COD05-005', 'Distilled Water Blank Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (120, 3, 'CAT-COD05', 'MFG-LOT-202604', 'COA-RL-COD-COD05-004', 'Distilled Water Blank Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (119, 3, 'CAT-COD05', 'MFG-LOT-202603', 'COA-RL-COD-COD05-003', 'Distilled Water Blank Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (118, 3, 'CAT-COD05', 'MFG-LOT-202602', 'COA-RL-COD-COD05-002', 'Distilled Water Blank Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (117, 3, 'CAT-COD05', 'MFG-LOT-202601', 'COA-RL-COD-COD05-001', 'Distilled Water Blank Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (116, 3, 'CAT-COD04', 'MFG-LOT-202605', 'COA-RL-COD-COD04-005', 'KHP Check Standard 500mg/L Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (115, 3, 'CAT-COD04', 'MFG-LOT-202604', 'COA-RL-COD-COD04-004', 'KHP Check Standard 500mg/L Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (114, 3, 'CAT-COD04', 'MFG-LOT-202603', 'COA-RL-COD-COD04-003', 'KHP Check Standard 500mg/L Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (113, 3, 'CAT-COD04', 'MFG-LOT-202602', 'COA-RL-COD-COD04-002', 'KHP Check Standard 500mg/L Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (112, 3, 'CAT-COD04', 'MFG-LOT-202601', 'COA-RL-COD-COD04-001', 'KHP Check Standard 500mg/L Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (111, 3, 'CAT-COD02', 'MFG-LOT-202605', 'COA-RL-COD-COD02-005', 'Catalyst Reagent Ag2SO4/H2SO4 Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (110, 3, 'CAT-COD02', 'MFG-LOT-202604', 'COA-RL-COD-COD02-004', 'Catalyst Reagent Ag2SO4/H2SO4 Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (109, 3, 'CAT-COD02', 'MFG-LOT-202603', 'COA-RL-COD-COD02-003', 'Catalyst Reagent Ag2SO4/H2SO4 Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (108, 3, 'CAT-COD02', 'MFG-LOT-202602', 'COA-RL-COD-COD02-002', 'Catalyst Reagent Ag2SO4/H2SO4 Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (107, 3, 'CAT-COD02', 'MFG-LOT-202601', 'COA-RL-COD-COD02-001', 'Catalyst Reagent Ag2SO4/H2SO4 Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (106, 3, 'CAT-COD01', 'MFG-LOT-202605', 'COA-RL-COD-COD01-005', 'Digestion Solution K2Cr2O7 Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (105, 3, 'CAT-COD01', 'MFG-LOT-202604', 'COA-RL-COD-COD01-004', 'Digestion Solution K2Cr2O7 Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (104, 3, 'CAT-COD01', 'MFG-LOT-202603', 'COA-RL-COD-COD01-003', 'Digestion Solution K2Cr2O7 Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (103, 3, 'CAT-COD01', 'MFG-LOT-202602', 'COA-RL-COD-COD01-002', 'Digestion Solution K2Cr2O7 Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (102, 3, 'CAT-COD01', 'MFG-LOT-202601', 'COA-RL-COD-COD01-001', 'Digestion Solution K2Cr2O7 Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (96, 3, 'CAT-FER-105', 'MFG-FER01-2026-05', 'CoA-FER01-2026-05.pdf', 'Ferroin Indicator Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (95, 3, 'CAT-FER-104', 'MFG-FER01-2026-04', 'CoA-FER01-2026-04.pdf', 'Ferroin Indicator Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (94, 3, 'CAT-FER-103', 'MFG-FER01-2026-03', 'CoA-FER01-2026-03.pdf', 'Ferroin Indicator Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (93, 3, 'CAT-FER-102', 'MFG-FER01-2026-02', 'CoA-FER01-2026-02.pdf', 'Ferroin Indicator Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (92, 3, 'CAT-FER-101', 'MFG-FER01-2026-01', 'CoA-FER01-2026-01.pdf', 'Ferroin Indicator Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (91, 3, 'CAT-SA-105', 'MFG-H2SO4-2026-05', 'CoA-H2SO4-2026-05.pdf', 'Sulfuric Acid Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (90, 3, 'CAT-SA-104', 'MFG-H2SO4-2026-04', 'CoA-H2SO4-2026-04.pdf', 'Sulfuric Acid Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (89, 3, 'CAT-SA-103', 'MFG-H2SO4-2026-03', 'CoA-H2SO4-2026-03.pdf', 'Sulfuric Acid Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (88, 3, 'CAT-SA-102', 'MFG-H2SO4-2026-02', 'CoA-H2SO4-2026-02.pdf', 'Sulfuric Acid Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (87, 3, 'CAT-SA-101', 'MFG-H2SO4-2026-01', 'CoA-H2SO4-2026-01.pdf', 'Sulfuric Acid Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (81, 3, 'CAT-FAS-105', 'MFG-FAS01-2026-05', 'CoA-FAS01-2026-05.pdf', 'Ferrous Ammonium Sulfate Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (80, 3, 'CAT-FAS-104', 'MFG-FAS01-2026-04', 'CoA-FAS01-2026-04.pdf', 'Ferrous Ammonium Sulfate Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (79, 3, 'CAT-FAS-103', 'MFG-FAS01-2026-03', 'CoA-FAS01-2026-03.pdf', 'Ferrous Ammonium Sulfate Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (78, 3, 'CAT-FAS-102', 'MFG-FAS01-2026-02', 'CoA-FAS01-2026-02.pdf', 'Ferrous Ammonium Sulfate Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (77, 3, 'CAT-FAS-101', 'MFG-FAS01-2026-01', 'CoA-FAS01-2026-01.pdf', 'Ferrous Ammonium Sulfate Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (101, 4, 'CAT-H2O-105', 'MFG-H2O01-2026-05', 'CoA-H2O01-2026-05.pdf', 'Type I Ultrapure Water Lot 5', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (100, 4, 'CAT-H2O-104', 'MFG-H2O01-2026-04', 'CoA-H2O01-2026-04.pdf', 'Type I Ultrapure Water Lot 4', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (99, 4, 'CAT-H2O-103', 'MFG-H2O01-2026-03', 'CoA-H2O01-2026-03.pdf', 'Type I Ultrapure Water Lot 3', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (98, 4, 'CAT-H2O-102', 'MFG-H2O01-2026-02', 'CoA-H2O01-2026-02.pdf', 'Type I Ultrapure Water Lot 2', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (97, 4, 'CAT-H2O-101', 'MFG-H2O01-2026-01', 'CoA-H2O01-2026-01.pdf', 'Type I Ultrapure Water Lot 1', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (128, 3, '258105', 'H2SO4-7741', 'COA-H2SO4-7741', 'Ultrapure Grade 95.0-98.0%', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (129, 3, '258105', 'H2SO4-7742', 'COA-H2SO4-7742', 'Ultrapure Grade 95.0-98.0%', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (130, 3, '258105', 'H2SO4-7743', 'COA-H2SO4-7743', 'Ultrapure Grade 95.0-98.0%', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (131, 3, '258105', 'H2SO4-7744', 'COA-H2SO4-7744', 'Ultrapure Grade 95.0-98.0%', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (132, 3, '258105', 'H2SO4-7745', 'COA-H2SO4-7745', 'Ultrapure Grade 95.0-98.0%', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (133, 3, 'M2837', 'HgSO4-3321', 'COA-HgSO4-3321', 'ACS Grade Powder', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (134, 3, 'M2837', 'HgSO4-3322', 'COA-HgSO4-3322', 'ACS Grade Powder', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (135, 3, 'M2837', 'HgSO4-3323', 'COA-HgSO4-3323', 'ACS Grade Powder', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (136, 3, 'M2837', 'HgSO4-3324', 'COA-HgSO4-3324', 'ACS Grade Powder', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (137, 3, 'M2837', 'HgSO4-3325', 'COA-HgSO4-3325', 'ACS Grade Powder', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (144, 1, 'CAT-HNO3-TMG', 'MFR-HNO3-TMG-2026-001', 'COA-HNO3-TMG-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (145, 1, 'CAT-HNO3-TMG', 'MFR-HNO3-TMG-2026-002', 'COA-HNO3-TMG-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (146, 1, 'CAT-HNO3-TMG', 'MFR-HNO3-TMG-2026-003', 'COA-HNO3-TMG-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (147, 1, 'CAT-HNO3-TMG', 'MFR-HNO3-TMG-2026-004', 'COA-HNO3-TMG-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (148, 1, 'CAT-HNO3-TMG', 'MFR-HNO3-TMG-2026-005', 'COA-HNO3-TMG-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (149, 1, 'CAT-HCL-TMG', 'MFR-HCL-TMG-2026-001', 'COA-HCL-TMG-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (150, 1, 'CAT-HCL-TMG', 'MFR-HCL-TMG-2026-002', 'COA-HCL-TMG-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (151, 1, 'CAT-HCL-TMG', 'MFR-HCL-TMG-2026-003', 'COA-HCL-TMG-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (152, 1, 'CAT-HCL-TMG', 'MFR-HCL-TMG-2026-004', 'COA-HCL-TMG-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (153, 1, 'CAT-HCL-TMG', 'MFR-HCL-TMG-2026-005', 'COA-HCL-TMG-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (154, 1, 'CAT-Y-IS-1000', 'MFR-Y-IS-1000-2026-001', 'COA-Y-IS-1000-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (155, 1, 'CAT-Y-IS-1000', 'MFR-Y-IS-1000-2026-002', 'COA-Y-IS-1000-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (156, 1, 'CAT-Y-IS-1000', 'MFR-Y-IS-1000-2026-003', 'COA-Y-IS-1000-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (157, 1, 'CAT-Y-IS-1000', 'MFR-Y-IS-1000-2026-004', 'COA-Y-IS-1000-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (158, 1, 'CAT-Y-IS-1000', 'MFR-Y-IS-1000-2026-005', 'COA-Y-IS-1000-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (159, 1, 'CAT-CD-STD-100', 'MFR-CD-STD-100-2026-001', 'COA-CD-STD-100-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (160, 1, 'CAT-CD-STD-100', 'MFR-CD-STD-100-2026-002', 'COA-CD-STD-100-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (161, 1, 'CAT-CD-STD-100', 'MFR-CD-STD-100-2026-003', 'COA-CD-STD-100-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (162, 1, 'CAT-CD-STD-100', 'MFR-CD-STD-100-2026-004', 'COA-CD-STD-100-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (163, 1, 'CAT-CD-STD-100', 'MFR-CD-STD-100-2026-005', 'COA-CD-STD-100-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (164, 1, 'CAT-CU-STD-100', 'MFR-CU-STD-100-2026-001', 'COA-CU-STD-100-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (165, 1, 'CAT-CU-STD-100', 'MFR-CU-STD-100-2026-002', 'COA-CU-STD-100-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (166, 1, 'CAT-CU-STD-100', 'MFR-CU-STD-100-2026-003', 'COA-CU-STD-100-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (167, 1, 'CAT-CU-STD-100', 'MFR-CU-STD-100-2026-004', 'COA-CU-STD-100-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (168, 1, 'CAT-CU-STD-100', 'MFR-CU-STD-100-2026-005', 'COA-CU-STD-100-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (169, 1, 'CAT-PB-STD-100', 'MFR-PB-STD-100-2026-001', 'COA-PB-STD-100-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (170, 1, 'CAT-PB-STD-100', 'MFR-PB-STD-100-2026-002', 'COA-PB-STD-100-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (171, 1, 'CAT-PB-STD-100', 'MFR-PB-STD-100-2026-003', 'COA-PB-STD-100-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (172, 1, 'CAT-PB-STD-100', 'MFR-PB-STD-100-2026-004', 'COA-PB-STD-100-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (173, 1, 'CAT-PB-STD-100', 'MFR-PB-STD-100-2026-005', 'COA-PB-STD-100-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (174, 1, 'CAT-ZN-STD-100', 'MFR-ZN-STD-100-2026-001', 'COA-ZN-STD-100-LOT-2026-01.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (175, 1, 'CAT-ZN-STD-100', 'MFR-ZN-STD-100-2026-002', 'COA-ZN-STD-100-LOT-2026-02.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (176, 1, 'CAT-ZN-STD-100', 'MFR-ZN-STD-100-2026-003', 'COA-ZN-STD-100-LOT-2026-03.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (177, 1, 'CAT-ZN-STD-100', 'MFR-ZN-STD-100-2026-004', 'COA-ZN-STD-100-LOT-2026-04.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (178, 1, 'CAT-ZN-STD-100', 'MFR-ZN-STD-100-2026-005', 'COA-ZN-STD-100-LOT-2026-05.pdf', 'Generated test lot for Metals Analysis in Liquids (EPA Method 200.7 / 200.2)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (180, 3, 'CAT-MSO4-SOL', 'MFG-LOT-2026-1', 'COA-REF-MSO4-SOL-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (181, 3, 'CAT-MSO4-SOL', 'MFG-LOT-2026-2', 'COA-REF-MSO4-SOL-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (182, 3, 'CAT-MSO4-SOL', 'MFG-LOT-2026-3', 'COA-REF-MSO4-SOL-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (183, 3, 'CAT-MSO4-SOL', 'MFG-LOT-2026-4', 'COA-REF-MSO4-SOL-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (184, 3, 'CAT-MSO4-SOL', 'MFG-LOT-2026-5', 'COA-REF-MSO4-SOL-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (185, 3, 'CAT-MSO4-PWD', 'MFG-LOT-2026-1', 'COA-REF-MSO4-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (186, 3, 'CAT-MSO4-PWD', 'MFG-LOT-2026-2', 'COA-REF-MSO4-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (187, 3, 'CAT-MSO4-PWD', 'MFG-LOT-2026-3', 'COA-REF-MSO4-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (188, 3, 'CAT-MSO4-PWD', 'MFG-LOT-2026-4', 'COA-REF-MSO4-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (189, 3, 'CAT-MSO4-PWD', 'MFG-LOT-2026-5', 'COA-REF-MSO4-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (190, 3, 'CAT-AAZ-SOL', 'MFG-LOT-2026-1', 'COA-REF-AAZ-SOL-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (191, 3, 'CAT-AAZ-SOL', 'MFG-LOT-2026-2', 'COA-REF-AAZ-SOL-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (192, 3, 'CAT-AAZ-SOL', 'MFG-LOT-2026-3', 'COA-REF-AAZ-SOL-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (193, 3, 'CAT-AAZ-SOL', 'MFG-LOT-2026-4', 'COA-REF-AAZ-SOL-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (194, 3, 'CAT-AAZ-SOL', 'MFG-LOT-2026-5', 'COA-REF-AAZ-SOL-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (195, 3, 'CAT-NAOH-PWD', 'MFG-LOT-2026-1', 'COA-REF-NAOH-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (196, 3, 'CAT-NAOH-PWD', 'MFG-LOT-2026-2', 'COA-REF-NAOH-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (197, 3, 'CAT-NAOH-PWD', 'MFG-LOT-2026-3', 'COA-REF-NAOH-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (198, 3, 'CAT-NAOH-PWD', 'MFG-LOT-2026-4', 'COA-REF-NAOH-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (199, 3, 'CAT-NAOH-PWD', 'MFG-LOT-2026-5', 'COA-REF-NAOH-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (200, 3, 'CAT-NAI-PWD', 'MFG-LOT-2026-1', 'COA-REF-NAI-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (201, 3, 'CAT-NAI-PWD', 'MFG-LOT-2026-2', 'COA-REF-NAI-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (202, 3, 'CAT-NAI-PWD', 'MFG-LOT-2026-3', 'COA-REF-NAI-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (203, 3, 'CAT-NAI-PWD', 'MFG-LOT-2026-4', 'COA-REF-NAI-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (204, 3, 'CAT-NAI-PWD', 'MFG-LOT-2026-5', 'COA-REF-NAI-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (205, 3, 'CAT-NAN3-PWD', 'MFG-LOT-2026-1', 'COA-REF-NAN3-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (206, 3, 'CAT-NAN3-PWD', 'MFG-LOT-2026-2', 'COA-REF-NAN3-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (207, 3, 'CAT-NAN3-PWD', 'MFG-LOT-2026-3', 'COA-REF-NAN3-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (208, 3, 'CAT-NAN3-PWD', 'MFG-LOT-2026-4', 'COA-REF-NAN3-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (209, 3, 'CAT-NAN3-PWD', 'MFG-LOT-2026-5', 'COA-REF-NAN3-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (210, 3, 'CAT-STS-SOL', 'MFG-LOT-2026-1', 'COA-REF-STS-SOL-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (211, 3, 'CAT-STS-SOL', 'MFG-LOT-2026-2', 'COA-REF-STS-SOL-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (212, 3, 'CAT-STS-SOL', 'MFG-LOT-2026-3', 'COA-REF-STS-SOL-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (213, 3, 'CAT-STS-SOL', 'MFG-LOT-2026-4', 'COA-REF-STS-SOL-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (214, 3, 'CAT-STS-SOL', 'MFG-LOT-2026-5', 'COA-REF-STS-SOL-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (215, 3, 'CAT-STS-PWD', 'MFG-LOT-2026-1', 'COA-REF-STS-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (216, 3, 'CAT-STS-PWD', 'MFG-LOT-2026-2', 'COA-REF-STS-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (217, 3, 'CAT-STS-PWD', 'MFG-LOT-2026-3', 'COA-REF-STS-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (218, 3, 'CAT-STS-PWD', 'MFG-LOT-2026-4', 'COA-REF-STS-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (219, 3, 'CAT-STS-PWD', 'MFG-LOT-2026-5', 'COA-REF-STS-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (220, 3, 'CAT-STR-SOL', 'MFG-LOT-2026-1', 'COA-REF-STR-SOL-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (221, 3, 'CAT-STR-SOL', 'MFG-LOT-2026-2', 'COA-REF-STR-SOL-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (222, 3, 'CAT-STR-SOL', 'MFG-LOT-2026-3', 'COA-REF-STR-SOL-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (223, 3, 'CAT-STR-SOL', 'MFG-LOT-2026-4', 'COA-REF-STR-SOL-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (224, 3, 'CAT-STR-SOL', 'MFG-LOT-2026-5', 'COA-REF-STR-SOL-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (225, 3, 'CAT-STR-PWD', 'MFG-LOT-2026-1', 'COA-REF-STR-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (226, 3, 'CAT-STR-PWD', 'MFG-LOT-2026-2', 'COA-REF-STR-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (227, 3, 'CAT-STR-PWD', 'MFG-LOT-2026-3', 'COA-REF-STR-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (228, 3, 'CAT-STR-PWD', 'MFG-LOT-2026-4', 'COA-REF-STR-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (229, 3, 'CAT-STR-PWD', 'MFG-LOT-2026-5', 'COA-REF-STR-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (230, 3, 'CAT-KIO3-SOL', 'MFG-LOT-2026-1', 'COA-REF-KIO3-SOL-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (231, 3, 'CAT-KIO3-SOL', 'MFG-LOT-2026-2', 'COA-REF-KIO3-SOL-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (232, 3, 'CAT-KIO3-SOL', 'MFG-LOT-2026-3', 'COA-REF-KIO3-SOL-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (233, 3, 'CAT-KIO3-SOL', 'MFG-LOT-2026-4', 'COA-REF-KIO3-SOL-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (234, 3, 'CAT-KIO3-SOL', 'MFG-LOT-2026-5', 'COA-REF-KIO3-SOL-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (235, 3, 'CAT-KIO3-PWD', 'MFG-LOT-2026-1', 'COA-REF-KIO3-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (236, 3, 'CAT-KIO3-PWD', 'MFG-LOT-2026-2', 'COA-REF-KIO3-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (237, 3, 'CAT-KIO3-PWD', 'MFG-LOT-2026-3', 'COA-REF-KIO3-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (238, 3, 'CAT-KIO3-PWD', 'MFG-LOT-2026-4', 'COA-REF-KIO3-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (239, 3, 'CAT-KIO3-PWD', 'MFG-LOT-2026-5', 'COA-REF-KIO3-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (240, 3, 'CAT-KI-PWD', 'MFG-LOT-2026-1', 'COA-REF-KI-PWD-LOT26-01', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (241, 3, 'CAT-KI-PWD', 'MFG-LOT-2026-2', 'COA-REF-KI-PWD-LOT26-02', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (242, 3, 'CAT-KI-PWD', 'MFG-LOT-2026-3', 'COA-REF-KI-PWD-LOT26-03', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (243, 3, 'CAT-KI-PWD', 'MFG-LOT-2026-4', 'COA-REF-KI-PWD-LOT26-04', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (244, 3, 'CAT-KI-PWD', 'MFG-LOT-2026-5', 'COA-REF-KI-PWD-LOT26-05', NULL, false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (352, 7, '1.04873.0250', 'MFG-KH2PO4PWD-2026-01', 'COA-KH2PO4PWD-2026-01', 'Supplier lot for KH2PO4PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (353, 7, '1.04873.0250', 'MFG-KH2PO4PWD-2026-02', 'COA-KH2PO4PWD-2026-02', 'Supplier lot for KH2PO4PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (354, 7, '1.04873.0250', 'MFG-KH2PO4PWD-2026-03', 'COA-KH2PO4PWD-2026-03', 'Supplier lot for KH2PO4PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (355, 7, '1.04873.0250', 'MFG-KH2PO4PWD-2026-04', 'COA-KH2PO4PWD-2026-04', 'Supplier lot for KH2PO4PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (356, 7, '1.04873.0250', 'MFG-KH2PO4PWD-2026-05', 'COA-KH2PO4PWD-2026-05', 'Supplier lot for KH2PO4PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (357, 7, '1.00468.0500', 'MFG-ASCACDPWD-2026-01', 'COA-ASCACDPWD-2026-01', 'Supplier lot for ASCACDPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (358, 7, '1.00468.0500', 'MFG-ASCACDPWD-2026-02', 'COA-ASCACDPWD-2026-02', 'Supplier lot for ASCACDPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (359, 7, '1.00468.0500', 'MFG-ASCACDPWD-2026-03', 'COA-ASCACDPWD-2026-03', 'Supplier lot for ASCACDPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (360, 7, '1.00468.0500', 'MFG-ASCACDPWD-2026-04', 'COA-ASCACDPWD-2026-04', 'Supplier lot for ASCACDPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (361, 7, '1.00468.0500', 'MFG-ASCACDPWD-2026-05', 'COA-ASCACDPWD-2026-05', 'Supplier lot for ASCACDPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (362, 7, '1.01182.0500', 'MFG-AMMMOLPWD-2026-01', 'COA-AMMMOLPWD-2026-01', 'Supplier lot for AMMMOLPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (363, 7, '1.01182.0500', 'MFG-AMMMOLPWD-2026-02', 'COA-AMMMOLPWD-2026-02', 'Supplier lot for AMMMOLPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (364, 7, '1.01182.0500', 'MFG-AMMMOLPWD-2026-03', 'COA-AMMMOLPWD-2026-03', 'Supplier lot for AMMMOLPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (365, 7, '1.01182.0500', 'MFG-AMMMOLPWD-2026-04', 'COA-AMMMOLPWD-2026-04', 'Supplier lot for AMMMOLPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (366, 7, '1.01182.0500', 'MFG-AMMMOLPWD-2026-05', 'COA-AMMMOLPWD-2026-05', 'Supplier lot for AMMMOLPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (367, 7, '1.08092.0250', 'MFG-SBKTARPWD-2026-01', 'COA-SBKTARPWD-2026-01', 'Supplier lot for SBKTARPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (368, 7, '1.08092.0250', 'MFG-SBKTARPWD-2026-02', 'COA-SBKTARPWD-2026-02', 'Supplier lot for SBKTARPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (369, 7, '1.08092.0250', 'MFG-SBKTARPWD-2026-03', 'COA-SBKTARPWD-2026-03', 'Supplier lot for SBKTARPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (370, 7, '1.08092.0250', 'MFG-SBKTARPWD-2026-04', 'COA-SBKTARPWD-2026-04', 'Supplier lot for SBKTARPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (371, 7, '1.08092.0250', 'MFG-SBKTARPWD-2026-05', 'COA-SBKTARPWD-2026-05', 'Supplier lot for SBKTARPWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (372, 7, '1.05091.0500', 'MFG-K2S2O8PWD-2026-01', 'COA-K2S2O8PWD-2026-01', 'Supplier lot for K2S2O8PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (373, 7, '1.05091.0500', 'MFG-K2S2O8PWD-2026-02', 'COA-K2S2O8PWD-2026-02', 'Supplier lot for K2S2O8PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (374, 7, '1.05091.0500', 'MFG-K2S2O8PWD-2026-03', 'COA-K2S2O8PWD-2026-03', 'Supplier lot for K2S2O8PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (375, 7, '1.05091.0500', 'MFG-K2S2O8PWD-2026-04', 'COA-K2S2O8PWD-2026-04', 'Supplier lot for K2S2O8PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (376, 7, '1.05091.0500', 'MFG-K2S2O8PWD-2026-05', 'COA-K2S2O8PWD-2026-05', 'Supplier lot for K2S2O8PWD (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (377, 7, '1.19898.0500', 'MFG-PO4STD50-2026-01', 'COA-PO4STD50-2026-01', 'Supplier lot for PO4STD50 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (378, 7, '1.19898.0500', 'MFG-PO4STD50-2026-02', 'COA-PO4STD50-2026-02', 'Supplier lot for PO4STD50 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (379, 7, '1.19898.0500', 'MFG-PO4STD50-2026-03', 'COA-PO4STD50-2026-03', 'Supplier lot for PO4STD50 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (380, 7, '1.19898.0500', 'MFG-PO4STD50-2026-04', 'COA-PO4STD50-2026-04', 'Supplier lot for PO4STD50 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (381, 7, '1.19898.0500', 'MFG-PO4STD50-2026-05', 'COA-PO4STD50-2026-05', 'Supplier lot for PO4STD50 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (382, 7, '1.19897.0500', 'MFG-PO4STD1-2026-01', 'COA-PO4STD1-2026-01', 'Supplier lot for PO4STD1 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (383, 7, '1.19897.0500', 'MFG-PO4STD1-2026-02', 'COA-PO4STD1-2026-02', 'Supplier lot for PO4STD1 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (384, 7, '1.19897.0500', 'MFG-PO4STD1-2026-03', 'COA-PO4STD1-2026-03', 'Supplier lot for PO4STD1 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (385, 7, '1.19897.0500', 'MFG-PO4STD1-2026-04', 'COA-PO4STD1-2026-04', 'Supplier lot for PO4STD1 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (386, 7, '1.19897.0500', 'MFG-PO4STD1-2026-05', 'COA-PO4STD1-2026-05', 'Supplier lot for PO4STD1 (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (387, 7, '1.00469.0250', 'MFG-ASCACDSOL-2026-01', 'COA-ASCACDSOL-2026-01', 'Supplier lot for ASCACDSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (388, 7, '1.00469.0250', 'MFG-ASCACDSOL-2026-02', 'COA-ASCACDSOL-2026-02', 'Supplier lot for ASCACDSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (389, 7, '1.00469.0250', 'MFG-ASCACDSOL-2026-03', 'COA-ASCACDSOL-2026-03', 'Supplier lot for ASCACDSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (390, 7, '1.00469.0250', 'MFG-ASCACDSOL-2026-04', 'COA-ASCACDSOL-2026-04', 'Supplier lot for ASCACDSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (391, 7, '1.00469.0250', 'MFG-ASCACDSOL-2026-05', 'COA-ASCACDSOL-2026-05', 'Supplier lot for ASCACDSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (392, 7, '1.01183.0500', 'MFG-ACDMOLSOL-2026-01', 'COA-ACDMOLSOL-2026-01', 'Supplier lot for ACDMOLSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (393, 7, '1.01183.0500', 'MFG-ACDMOLSOL-2026-02', 'COA-ACDMOLSOL-2026-02', 'Supplier lot for ACDMOLSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (394, 7, '1.01183.0500', 'MFG-ACDMOLSOL-2026-03', 'COA-ACDMOLSOL-2026-03', 'Supplier lot for ACDMOLSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (395, 7, '1.01183.0500', 'MFG-ACDMOLSOL-2026-04', 'COA-ACDMOLSOL-2026-04', 'Supplier lot for ACDMOLSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (396, 7, '1.01183.0500', 'MFG-ACDMOLSOL-2026-05', 'COA-ACDMOLSOL-2026-05', 'Supplier lot for ACDMOLSOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (397, 7, '1.05092.0500', 'MFG-K2S2O8SOL-2026-01', 'COA-K2S2O8SOL-2026-01', 'Supplier lot for K2S2O8SOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (398, 7, '1.05092.0500', 'MFG-K2S2O8SOL-2026-02', 'COA-K2S2O8SOL-2026-02', 'Supplier lot for K2S2O8SOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (399, 7, '1.05092.0500', 'MFG-K2S2O8SOL-2026-03', 'COA-K2S2O8SOL-2026-03', 'Supplier lot for K2S2O8SOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (400, 7, '1.05092.0500', 'MFG-K2S2O8SOL-2026-04', 'COA-K2S2O8SOL-2026-04', 'Supplier lot for K2S2O8SOL (EN ISO 6878:2004)', false, NULL);
INSERT INTO public.reagent_supplier_lots VALUES (401, 7, '1.05092.0500', 'MFG-K2S2O8SOL-2026-05', 'COA-K2S2O8SOL-2026-05', 'Supplier lot for K2S2O8SOL (EN ISO 6878:2004)', false, NULL);


--
-- Data for Name: reagent_suppliers; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (1, 'Merck / Sigma-Aldrich');
INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (2, 'NIST / Sigma');
INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (3, 'Sigma-Aldrich');
INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (4, 'In-House Purifier');
INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (5, 'Millipore');
INSERT INTO public.reagent_suppliers OVERRIDING SYSTEM VALUE VALUES (7, 'Merck Millipore');


--
-- Data for Name: reception_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reception_tests VALUES (2, 1);
INSERT INTO public.reception_tests VALUES (2, 5);
INSERT INTO public.reception_tests VALUES (6, 1);
INSERT INTO public.reception_tests VALUES (6, 3);
INSERT INTO public.reception_tests VALUES (7, 1);
INSERT INTO public.reception_tests VALUES (7, 3);
INSERT INTO public.reception_tests VALUES (7, 4);
INSERT INTO public.reception_tests VALUES (3, 1);
INSERT INTO public.reception_tests VALUES (3, 3);
INSERT INTO public.reception_tests VALUES (3, 4);
INSERT INTO public.reception_tests VALUES (10, 2);
INSERT INTO public.reception_tests VALUES (10, 3);
INSERT INTO public.reception_tests VALUES (12, 2);
INSERT INTO public.reception_tests VALUES (12, 4);
INSERT INTO public.reception_tests VALUES (13, 4);
INSERT INTO public.reception_tests VALUES (13, 5);
INSERT INTO public.reception_tests VALUES (15, 1);
INSERT INTO public.reception_tests VALUES (15, 3);
INSERT INTO public.reception_tests VALUES (15, 4);
INSERT INTO public.reception_tests VALUES (17, 1);
INSERT INTO public.reception_tests VALUES (17, 3);
INSERT INTO public.reception_tests VALUES (17, 4);
INSERT INTO public.reception_tests VALUES (5, 2);
INSERT INTO public.reception_tests VALUES (5, 3);
INSERT INTO public.reception_tests VALUES (18, 2);
INSERT INTO public.reception_tests VALUES (18, 3);
INSERT INTO public.reception_tests VALUES (19, 4);
INSERT INTO public.reception_tests VALUES (19, 1);
INSERT INTO public.reception_tests VALUES (19, 3);


--
-- Data for Name: reception_types; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reception_types VALUES (1, 'Certification');
INSERT INTO public.reception_types VALUES (2, 'Verification');
INSERT INTO public.reception_types VALUES (3, 'Category Verification');


--
-- Data for Name: receptions; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (5, 2, 59, NULL, NULL, false, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (16, 1, 6, NULL, NULL, false, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (18, 2, 59, NULL, NULL, false, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (7, 2, 60, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'eum', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (9, 1, 69, NULL, NULL, false, 1, '2025-12-13 18:17:42.218999+02', 'ipsa veniam eos aperiam ad voluptatibus', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (10, 2, 59, NULL, NULL, true, 8, '2025-12-13 18:17:42.218999+02', 'laborum accusantium alias facere
omnis fuga velit eaque mollitia reprehenderit
a aperiam veritatis impedit
', true, 8, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (11, 1, 60, NULL, NULL, true, 8, '2025-12-13 18:17:42.218999+02', 'earum reprehenderit natus officiis voluptas neque
occaecati dolor ea dicta
 vitae explicabo exercitationem', true, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (13, 2, 69, NULL, NULL, false, 8, '2025-12-13 18:17:42.218999+02', 'minima ea quo maxime expedita placeat
laudantium dolor eos corporis asperiores vel', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (14, 1, 66, NULL, NULL, false, 8, '2025-12-13 18:17:42.218999+02', 'similique dolorem nam aut blanditiis', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (15, 2, 56, NULL, NULL, false, 8, '2025-12-13 18:17:42.218999+02', 'vitae in omnis iusto cumque', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (20, 1, 34, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'eos odio iste sed facere rem natus', true, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (21, 1, 35, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'perspiciatis vero amet qui vero', true, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (22, 1, 63, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'odio voluptatibus quidem voluptatum expedita', true, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (1, 1, 60, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'dolorem ullam est ipsum aspernatur cumque libero deserunt', true, 1, '2025-12-13 18:17:42.218999+02', 'officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (2, 2, 70, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'voluptas soluta similique nam deleniti tempora', true, 1, '2025-12-13 18:17:42.218999+02', 'accusantium blanditiis perferendis voluptate cum porro omnis tempore magnam', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (4, 2, 60, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'nobis', true, 1, '2025-12-13 18:17:42.218999+02', 'eligendi quo vero hic', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (8, 1, 69, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'tempora ducimus cupiditate molestias repudiandae', true, 1, '2025-12-13 18:17:42.218999+02', 'cumque architecto hic ea', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (19, 3, NULL, 'harum optio magni repellendus modi', 1, false, 1, '2025-12-13 18:17:42.218999+02', NULL, false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (12, 3, NULL, 'quos explicabo iusto cum modi ipsam', 2, false, 8, '2025-12-13 18:17:42.218999+02', 'id consectetur nihil quae est
error aut enim adipisci voluptatum', false, NULL, NULL, NULL, false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (3, 3, NULL, 'Et Laudantium Dicta', 1, true, 1, '2025-12-13 18:17:42.218999+02', 'sunt quam sunt ipsum quibusdam', true, 1, '2025-12-13 18:17:42.218999+02', 'accusamus veniam maiores ad sequi sapiente deleniti', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (6, 3, NULL, 'quibusdam', 1, true, 1, '2025-12-13 18:17:42.218999+02', 'in', true, 1, '2025-12-13 18:17:42.218999+02', 'explicabo voluptatem id', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (17, 2, 60, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', '- Minima voluptates hic commodi id iure accusamus.
- Reprehenderit dolorem exercitationem laboriosam quidem autem.
- Quas minus dignissimos neque corrupti consectetur', false, NULL, NULL, NULL, true, 1, '2025-12-13 18:17:42.218999+02', '- Quam soluta eius cupiditate atque labore modi.
- Quos tempore explicabo iste voluptas laborum pariatur.');
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (23, 1, 72, NULL, NULL, true, 1, '2026-07-06 17:54:38.07391+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', true, 1, '2026-07-06 17:54:38.092545+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (24, 1, 73, NULL, NULL, true, 1, '2026-07-07 19:56:30.874243+03', '', true, 1, '2026-07-07 19:56:30.890227+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (25, 1, 74, NULL, NULL, true, 1, '2026-07-09 18:53:03.930895+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', true, 1, '2026-07-09 18:53:03.948756+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (26, 1, 75, NULL, NULL, true, 1, '2026-07-11 23:02:03.447387+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', true, 1, '2026-07-11 23:02:03.460037+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (27, 1, 76, NULL, NULL, true, 1, '2026-07-17 21:45:07.062129+03', 'Veritatis itaque quis soluta labore tenetur', true, 1, '2026-07-17 21:45:07.08018+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (28, 1, 127, NULL, NULL, true, 1, '2026-09-12 18:24:23.346017+03', 'Nesciunt sed quibusdam molestiae non.', true, 1, '2026-09-12 18:24:23.391077+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (29, 1, 102, NULL, NULL, true, 1, '2026-09-16 22:27:19.140992+03', 'Sunt saepe veniam recusandae ex fuga id', true, 1, '2026-09-16 22:27:19.160927+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (30, 1, 143, NULL, NULL, true, 1, '2026-09-17 15:36:20.977287+03', 'Officia dignissimos tempora commodi ', true, 1, '2026-09-17 15:36:21.01911+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (31, 1, 77, NULL, NULL, true, 1, '2026-10-10 16:25:10.787259+03', 'Veritatis itaque quis soluta labore tenetur', true, 1, '2026-10-10 16:25:10.8277+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (32, 1, 179, NULL, NULL, true, 1, '2026-10-10 16:50:33.009903+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', true, 1, '2026-10-10 16:50:33.024382+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (33, 1, 251, NULL, NULL, true, 1, '2026-10-14 21:47:37.29484+03', 'Pellentesque consectetuer gravida nunc. Mauris aliquet nulla sed nibh. Proin fermentum leo vel orci.', true, 1, '2026-10-14 21:47:37.3128+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (34, 1, 210, NULL, NULL, true, 1, '2026-10-14 21:50:49.315996+03', 'Proin dictum elementum velit. Fusce euismod consequat ante.', true, 1, '2026-10-14 21:50:49.327301+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (35, 1, 250, NULL, NULL, true, 1, '2026-10-14 21:55:38.770262+03', 'Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur.', true, 1, '2026-10-14 21:55:38.783019+03', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (36, 1, 452, NULL, NULL, true, 1, '2026-12-18 17:55:27.987341+02', 'Nam elit agna, hendrerit sit amet, tincidunt ac, viverra sed, nulla.', true, 1, '2026-12-18 17:55:28.004798+02', 'Automatically received', false, NULL, NULL, NULL);
INSERT INTO public.receptions OVERRIDING SYSTEM VALUE VALUES (37, 1, 453, NULL, NULL, true, 1, '2026-12-18 23:22:15.716977+02', 'Ut pharetra augue nec augue. Nam elit agna, hendrerit sit amet, tincidunt ac, viverra sed, nulla. Donec porta diam eu massa.', true, 1, '2026-12-18 23:22:15.752942+02', 'Automatically received', false, NULL, NULL, NULL);


--
-- Data for Name: report_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.report_tests VALUES (20, 14, 1, 0, 434, NULL, NULL);
INSERT INTO public.report_tests VALUES (20, 15, 1, 0, 1172.5, NULL, NULL);
INSERT INTO public.report_tests VALUES (20, 15, 2, 0, 239.5, NULL, NULL);
INSERT INTO public.report_tests VALUES (20, 15, 3, 0, 5, NULL, NULL);
INSERT INTO public.report_tests VALUES (21, 2, 2, 0, 212, NULL, NULL);
INSERT INTO public.report_tests VALUES (21, 5, 3, 0, 391.2, NULL, NULL);
INSERT INTO public.report_tests VALUES (21, 9, 1, 0, 3653.6, NULL, NULL);
INSERT INTO public.report_tests VALUES (21, 9, 2, 0, 464.7, NULL, NULL);
INSERT INTO public.report_tests VALUES (21, 9, 3, 0, 8, NULL, NULL);
INSERT INTO public.report_tests VALUES (22, 16, 1, 0, 5467, NULL, NULL);
INSERT INTO public.report_tests VALUES (22, 17, 3, 0, 1134, NULL, NULL);
INSERT INTO public.report_tests VALUES (22, 31, 1, 0, 4654, NULL, NULL);
INSERT INTO public.report_tests VALUES (23, 19, 1, 0, 156, NULL, NULL);
INSERT INTO public.report_tests VALUES (23, 20, 1, 0, 789, NULL, NULL);
INSERT INTO public.report_tests VALUES (23, 21, 1, 0, 40646.3, NULL, NULL);
INSERT INTO public.report_tests VALUES (23, 21, 2, 0, 545.7, NULL, NULL);
INSERT INTO public.report_tests VALUES (23, 21, 3, 0, 89, NULL, NULL);
INSERT INTO public.report_tests VALUES (24, 40, 28, 0, 1999.67, NULL, NULL);
INSERT INTO public.report_tests VALUES (24, 40, 38, 0, 2, NULL, NULL);
INSERT INTO public.report_tests VALUES (24, 40, 37, 0, 224422, NULL, NULL);
INSERT INTO public.report_tests VALUES (24, 40, 37, 1, 336633, NULL, NULL);
INSERT INTO public.report_tests VALUES (24, 40, 37, 2, 44844, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 39, 3, 0, 150, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 39, 4, 0, 600.5, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 3, 0, 454.34, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 28, 0, 175.5, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 37, 0, 111, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 37, 1, 333, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 37, 2, 444, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 38, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (25, 46, 41, 0, 1, NULL, NULL);
INSERT INTO public.report_tests VALUES (26, 47, 28, 0, 252.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (26, 47, 37, 0, 222, NULL, NULL);
INSERT INTO public.report_tests VALUES (26, 47, 37, 1, 333, NULL, NULL);
INSERT INTO public.report_tests VALUES (26, 47, 38, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (27, 48, 28, 0, 192.6, NULL, NULL);
INSERT INTO public.report_tests VALUES (27, 48, 37, 0, 333, NULL, NULL);
INSERT INTO public.report_tests VALUES (27, 48, 37, 1, 444, NULL, NULL);
INSERT INTO public.report_tests VALUES (27, 48, 38, 0, 2, NULL, NULL);
INSERT INTO public.report_tests VALUES (28, 48, 28, 0, 192.6, NULL, NULL);
INSERT INTO public.report_tests VALUES (28, 48, 37, 0, 333, NULL, NULL);
INSERT INTO public.report_tests VALUES (28, 48, 37, 1, 444, NULL, NULL);
INSERT INTO public.report_tests VALUES (28, 48, 38, 0, 2, NULL, NULL);
INSERT INTO public.report_tests VALUES (28, 49, 3, 0, 862.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (29, 54, 51, 0, 44.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (29, 54, 52, 0, 2, NULL, NULL);
INSERT INTO public.report_tests VALUES (30, 55, 55, 0, 25, NULL, NULL);
INSERT INTO public.report_tests VALUES (30, 55, 56, 0, 3.27, NULL, NULL);
INSERT INTO public.report_tests VALUES (30, 55, 57, 0, 4, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 62, 0, 0.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 63, 0, 0.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 64, 0, 0.032, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 65, 0, 5, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 62, 4, 0.36, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 62, 3, 0.44, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 62, 2, 0.42, NULL, NULL);
INSERT INTO public.report_tests VALUES (31, 56, 62, 1, 0.38, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 66, 0, 52.1, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 66, 1, 49.5, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 66, 2, 50.8, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 66, 3, 51.6, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 72, 0, 51.0, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 73, 0, 2.312, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 73, 1, 2.298, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 73, 2, 2.325, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 73, 3, 2.305, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 74, 0, 0.47, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 75, 0, 4, NULL, NULL);
INSERT INTO public.report_tests VALUES (32, 57, 76, 0, 93.9, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 78, 0, 5015, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 85, 0, 0, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 86, 0, 250, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 87, 0, 1750, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 88, 0, 1500, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 89, 0, 1010, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 90, 0, 500, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 91, 0, 100, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 92, 0, 95, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 93, 0, 60, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 94, 0, 30, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 95, 0, 10.1, NULL, NULL);
INSERT INTO public.report_tests VALUES (33, 58, 96, 0, 0.10, NULL, NULL);
INSERT INTO public.report_tests VALUES (34, 59, 112, 0, 0.099703, NULL, NULL);
INSERT INTO public.report_tests VALUES (34, 59, 114, 0, 0.10, NULL, NULL);
INSERT INTO public.report_tests VALUES (34, 59, 117, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 128, 0, 0.0638, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 129, 0, 0.02, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 130, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 131, 0, 0.200, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 135, 0, 0.0417, NULL, NULL);
INSERT INTO public.report_tests VALUES (35, 60, 136, 0, 0.2500, NULL, NULL);
INSERT INTO public.report_tests VALUES (36, 61, 105, 0, 96.2, NULL, NULL);
INSERT INTO public.report_tests VALUES (36, 61, 143, 0, 100.200000, NULL, NULL);
INSERT INTO public.report_tests VALUES (37, 62, 114, 0, 0.10, NULL, NULL);
INSERT INTO public.report_tests VALUES (37, 62, 117, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (37, 62, 149, 0, 0.099703, NULL, NULL);
INSERT INTO public.report_tests VALUES (38, 63, 105, 0, 95.7, NULL, NULL);
INSERT INTO public.report_tests VALUES (38, 63, 143, 0, 99.70300000, NULL, NULL);
INSERT INTO public.report_tests VALUES (38, 63, 149, 0, 0.099703, NULL, NULL);
INSERT INTO public.report_tests VALUES (39, 65, 150, 0, 0.025, NULL, NULL);
INSERT INTO public.report_tests VALUES (39, 65, 155, 0, 0.0250, NULL, NULL);
INSERT INTO public.report_tests VALUES (39, 65, 161, 0, 0.10, NULL, NULL);
INSERT INTO public.report_tests VALUES (39, 65, 162, 0, 3, NULL, NULL);
INSERT INTO public.report_tests VALUES (40, 66, 156, 0, 0.05, NULL, NULL);
INSERT INTO public.report_tests VALUES (41, 64, 155, 0, 0.025, NULL, NULL);
INSERT INTO public.report_tests VALUES (41, 64, 156, 0, 0.05, NULL, NULL);
INSERT INTO public.report_tests VALUES (41, 64, 157, 0, 18.40, NULL, NULL);
INSERT INTO public.report_tests VALUES (42, 68, 51, 0, 44.4, NULL, NULL);
INSERT INTO public.report_tests VALUES (42, 68, 52, 0, 2, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 78, 0, 5015, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 96, 0, 0.10, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 0, 0, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 1, 250, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 2, 1750, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 3, 1500, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 4, 1010, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 172, 5, 500, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 173, 0, 100, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 173, 1, 95, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 173, 2, 60, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 173, 3, 30, NULL, NULL);
INSERT INTO public.report_tests VALUES (43, 69, 173, 4, 10.1, NULL, NULL);


--
-- Data for Name: reports; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (20, 1, true, 1, '2025-12-13 18:17:42.218999+02', 'quisquam hic eius iste aliquid ', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (21, 2, true, 1, '2025-12-13 18:17:42.218999+02', 'dolore ad quibusdam ea temporibus', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (22, 3, true, 1, '2025-12-13 18:17:42.218999+02', 'ipsa dolorem a rem est fugiat', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (23, 8, true, 1, '2025-12-13 18:17:42.218999+02', 'optio praesentium quidem impedit molestiae reprehenderit', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (24, 20, true, 1, '2025-12-13 18:17:42.218999+02', 'reprehenderit itaque eius ', NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'Replaced by new report #25');
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (25, 20, true, 1, '2025-12-13 18:17:42.218999+02', 'soluta reiciendis ipsam optio suscipit officia ', 24, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (26, 21, true, 1, '2025-12-13 18:17:42.218999+02', 'velit autem minima dolore', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (27, 22, true, 1, '2025-12-13 18:17:42.218999+02', 'quia quia magni a veritatis', NULL, true, 1, '2025-12-13 18:17:42.218999+02', 'Replaced by new report #28');
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (28, 22, true, 1, '2025-12-13 18:17:42.218999+02', 'libero perspiciatis laboriosam iusto similique', 27, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (29, 23, true, 1, '2026-07-06 19:38:26.681426+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (30, 24, true, 1, '2026-07-07 20:03:14.961252+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (31, 25, true, 1, '2026-07-10 01:38:28.67761+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (32, 26, true, 1, '2026-07-11 23:06:01.264019+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (33, 27, true, 1, '2026-07-17 22:00:16.161079+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (34, 28, true, 1, '2026-09-15 21:29:01.088395+03', 'Consequuntur iusto optio impedit iusto nihil quia', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (35, 29, true, 1, '2026-09-16 22:47:00.112933+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (36, 30, true, 1, '2026-09-17 15:44:36.667571+03', 'Sunt saepe veniam recusandae ex fuga id', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (37, 31, true, 1, '2026-10-10 16:33:41.737689+03', 'Commodi ratione vero dicta maxime', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (38, 32, true, 1, '2026-10-10 17:45:24.130994+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (39, 34, true, 1, '2026-10-14 21:54:39.450148+03', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (40, 35, true, 1, '2026-10-14 21:56:38.718525+03', 'Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (41, 33, true, 1, '2026-10-14 21:58:05.389368+03', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (42, 36, true, 1, '2026-12-18 17:58:39.54644+02', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.reports OVERRIDING SYSTEM VALUE VALUES (43, 37, true, 1, '2026-12-18 23:49:22.9149+02', 'Pellentesque malesuada nulla a mi. Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', NULL, false, NULL, NULL, NULL);


--
-- Data for Name: sop_versions; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (1, 1, '1.0', 'EDMS-SOP-N1-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (2, 1, '2.0', 'EDMS-SOP-N1-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (3, 2, '1.0', 'EDMS-SOP-N1-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (4, 2, '2.0', 'EDMS-SOP-N1-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (5, 3, '1.0', 'EDMS-SOP-N1-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (6, 3, '2.0', 'EDMS-SOP-N1-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (7, 4, '1.0', 'EDMS-SOP-N1-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (8, 4, '2.0', 'EDMS-SOP-N1-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (9, 5, '1.0', 'EDMS-SOP-N1-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (10, 5, '2.0', 'EDMS-SOP-N1-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (11, 6, '1.0', 'EDMS-SOP-N2-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (12, 6, '2.0', 'EDMS-SOP-N2-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (13, 7, '1.0', 'EDMS-SOP-N2-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (14, 7, '2.0', 'EDMS-SOP-N2-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (15, 8, '1.0', 'EDMS-SOP-N2-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (16, 8, '2.0', 'EDMS-SOP-N2-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (17, 9, '1.0', 'EDMS-SOP-N2-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (18, 9, '2.0', 'EDMS-SOP-N2-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (19, 10, '1.0', 'EDMS-SOP-N3-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (20, 10, '2.0', 'EDMS-SOP-N3-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (21, 11, '1.0', 'EDMS-SOP-N3-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (22, 11, '2.0', 'EDMS-SOP-N3-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (23, 12, '1.0', 'EDMS-SOP-N3-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (24, 12, '2.0', 'EDMS-SOP-N3-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (25, 13, '1.0', 'EDMS-SOP-N3-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (26, 13, '2.0', 'EDMS-SOP-N3-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (27, 14, '1.0', 'EDMS-SOP-N3-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (28, 14, '2.0', 'EDMS-SOP-N3-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (29, 15, '1.0', 'EDMS-SOP-N4-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (30, 15, '2.0', 'EDMS-SOP-N4-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (31, 16, '1.0', 'EDMS-SOP-N4-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (32, 16, '2.0', 'EDMS-SOP-N4-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (33, 17, '1.0', 'EDMS-SOP-N4-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (34, 17, '2.0', 'EDMS-SOP-N4-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (35, 18, '1.0', 'EDMS-SOP-N4-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (36, 18, '2.0', 'EDMS-SOP-N4-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (37, 19, '1.0', 'EDMS-SOP-N6-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (38, 19, '2.0', 'EDMS-SOP-N6-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (39, 20, '1.0', 'EDMS-SOP-N6-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (40, 20, '2.0', 'EDMS-SOP-N6-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (41, 21, '1.0', 'EDMS-SOP-N6-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (42, 21, '2.0', 'EDMS-SOP-N6-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (43, 22, '1.0', 'EDMS-SOP-N6-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (44, 22, '2.0', 'EDMS-SOP-N6-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (45, 23, '1.0', 'EDMS-SOP-N5-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (46, 23, '2.0', 'EDMS-SOP-N5-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (47, 24, '1.0', 'EDMS-SOP-N5-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (48, 24, '2.0', 'EDMS-SOP-N5-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (49, 25, '1.0', 'EDMS-SOP-N5-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (50, 25, '2.0', 'EDMS-SOP-N5-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (51, 26, '1.0', 'EDMS-SOP-N5-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (52, 26, '2.0', 'EDMS-SOP-N5-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (53, 27, '1.0', 'EDMS-SOP-N5-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (54, 27, '2.0', 'EDMS-SOP-N5-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (55, 28, '1.0', 'EDMS-SOP-N7-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (56, 28, '2.0', 'EDMS-SOP-N7-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (57, 29, '1.0', 'EDMS-SOP-N7-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (58, 29, '2.0', 'EDMS-SOP-N7-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (59, 30, '1.0', 'EDMS-SOP-N7-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (60, 30, '2.0', 'EDMS-SOP-N7-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (61, 31, '1.0', 'EDMS-SOP-N7-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (62, 31, '2.0', 'EDMS-SOP-N7-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (63, 32, '1.0', 'EDMS-SOP-N7-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (64, 32, '2.0', 'EDMS-SOP-N7-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (65, 33, '1.0', 'EDMS-SOP-N8-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (66, 33, '2.0', 'EDMS-SOP-N8-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (67, 34, '1.0', 'EDMS-SOP-N8-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (68, 34, '2.0', 'EDMS-SOP-N8-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (69, 35, '1.0', 'EDMS-SOP-N8-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (70, 35, '2.0', 'EDMS-SOP-N8-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (71, 36, '1.0', 'EDMS-SOP-N8-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (72, 36, '2.0', 'EDMS-SOP-N8-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (73, 37, '1.0', 'EDMS-SOP-N9-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (74, 37, '2.0', 'EDMS-SOP-N9-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (75, 38, '1.0', 'EDMS-SOP-N9-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (76, 38, '2.0', 'EDMS-SOP-N9-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (77, 39, '1.0', 'EDMS-SOP-N9-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (78, 39, '2.0', 'EDMS-SOP-N9-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (79, 40, '1.0', 'EDMS-SOP-N9-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (80, 40, '2.0', 'EDMS-SOP-N9-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (81, 41, '1.0', 'EDMS-SOP-N9-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (82, 41, '2.0', 'EDMS-SOP-N9-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (83, 42, '1.0', 'EDMS-SOP-N10-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (84, 42, '2.0', 'EDMS-SOP-N10-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (85, 43, '1.0', 'EDMS-SOP-N10-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (86, 43, '2.0', 'EDMS-SOP-N10-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (87, 44, '1.0', 'EDMS-SOP-N10-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (88, 44, '2.0', 'EDMS-SOP-N10-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (89, 45, '1.0', 'EDMS-SOP-N10-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (90, 45, '2.0', 'EDMS-SOP-N10-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (91, 46, '1.0', 'EDMS-SOP-N11-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (92, 46, '2.0', 'EDMS-SOP-N11-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (93, 47, '1.0', 'EDMS-SOP-N11-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (94, 47, '2.0', 'EDMS-SOP-N11-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (95, 48, '1.0', 'EDMS-SOP-N11-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (96, 48, '2.0', 'EDMS-SOP-N11-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (97, 49, '1.0', 'EDMS-SOP-N11-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (98, 49, '2.0', 'EDMS-SOP-N11-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (99, 50, '1.0', 'EDMS-SOP-N11-05-V1_0', 'Initial superseded draft version', false, '2026-04-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (100, 50, '2.0', 'EDMS-SOP-N11-05-V2_0', 'Current active version approved for testing', true, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (101, 51, '1.0', 'EDMS-SOP-N12-01-V1_0', 'Initial superseded draft version', false, '2026-08-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (102, 51, '2.0', 'EDMS-SOP-N12-01-V2_0', 'Current active version approved for testing', true, '2026-09-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (103, 52, '1.0', 'EDMS-SOP-N12-02-V1_0', 'Initial superseded draft version', false, '2026-07-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (104, 52, '2.0', 'EDMS-SOP-N12-02-V2_0', 'Current active version approved for testing', true, '2026-08-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (105, 53, '1.0', 'EDMS-SOP-N12-03-V1_0', 'Initial superseded draft version', false, '2026-06-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (106, 53, '2.0', 'EDMS-SOP-N12-03-V2_0', 'Current active version approved for testing', true, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (107, 54, '1.0', 'EDMS-SOP-N12-04-V1_0', 'Initial superseded draft version', false, '2026-05-04 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (108, 54, '2.0', 'EDMS-SOP-N12-04-V2_0', 'Current active version approved for testing', true, '2026-06-02 23:41:34.840384+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (109, 55, '1.0', 'SOP-COD-001-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (110, 56, '1.0', 'SOP-COD-002-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (111, 57, '1.0', 'SOP-COD-003-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (112, 58, '1.0', 'SOP-COD-004-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (113, 59, '1.0', 'SOP-COD-005-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (114, 60, '1.0', 'SOP-ENV-001-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (115, 61, '1.0', 'SOP-ENV-002-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (116, 62, '1.0', 'SOP-EQP-001-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (117, 63, '1.0', 'SOP-QC-001-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (118, 64, '1.0', 'SOP-DAT-001-V1', 'Initial publication.', false, '2022-01-15 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (119, 55, '2.0', 'SOP-COD-001-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (120, 56, '2.0', 'SOP-COD-002-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (121, 57, '2.0', 'SOP-COD-003-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (122, 58, '2.0', 'SOP-COD-004-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (123, 59, '2.0', 'SOP-COD-005-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (124, 60, '2.0', 'SOP-ENV-001-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (125, 61, '2.0', 'SOP-ENV-002-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (126, 62, '2.0', 'SOP-EQP-001-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (127, 63, '2.0', 'SOP-QC-001-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (128, 64, '2.0', 'SOP-DAT-001-V2', 'Periodic review update conforming to ISO/IEC 17025:2017.', true, '2024-01-10 12:00:00+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (129, 65, '2.0', 'EDMS-2025-014', 'Updated dual-zone temp validation parameters', true, '2026-03-09 15:21:56.121192+02');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (130, 65, '1.0', 'EDMS-2024-001', 'Initial release', false, '2024-09-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (131, 66, '2.0', 'EDMS-2025-015', 'Revised FAS standardization and KHP check protocol', true, '2026-04-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (132, 66, '1.0', 'EDMS-2024-002', 'Initial release', false, '2024-09-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (133, 67, '2.0', 'EDMS-2025-016', 'Updated dispension volume uncertainty tolerances', true, '2026-05-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (134, 67, '1.0', 'EDMS-2024-003', 'Initial release', false, '2024-09-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (135, 68, '2.0', 'EDMS-2025-017', 'Added daily internal check procedure', true, '2026-06-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (136, 68, '1.0', 'EDMS-2024-004', 'Initial release', false, '2024-09-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (137, 69, '2.0', 'EDMS-2025-018', 'Included fume hood face velocity verification procedures', true, '2026-07-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (138, 69, '1.0', 'EDMS-2024-005', 'Initial release', false, '2024-09-09 15:21:56.121192+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (139, 70, '1.0', 'EDMS-12345', 'Consequuntur iusto optio impedit iusto nihil quia', true, '2026-09-16 21:37:01.390793+03');
INSERT INTO public.sop_versions OVERRIDING SYSTEM VALUE VALUES (140, 71, '1.0', 'EDMS-SOP-QC-P-6878-V1', 'Initial controlled release aligned with EN ISO 6878:2004.', true, '2026-11-19 15:25:37.417171+02');


--
-- Data for Name: sops; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (1, 'SOP-N1-01', 'SOP 1 for Norm A', 1, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (2, 'SOP-N1-02', 'SOP 2 for Norm A', 1, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (3, 'SOP-N1-03', 'SOP 3 for Norm A', 1, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (4, 'SOP-N1-04', 'SOP 4 for Norm A', 1, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (5, 'SOP-N1-05', 'SOP 5 for Norm A', 1, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (6, 'SOP-N2-01', 'SOP 1 for Norm B', 2, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (7, 'SOP-N2-02', 'SOP 2 for Norm B', 2, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (8, 'SOP-N2-03', 'SOP 3 for Norm B', 2, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (9, 'SOP-N2-04', 'SOP 4 for Norm B', 2, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (10, 'SOP-N3-01', 'SOP 1 for Norm C', 3, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (11, 'SOP-N3-02', 'SOP 2 for Norm C', 3, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (12, 'SOP-N3-03', 'SOP 3 for Norm C', 3, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (13, 'SOP-N3-04', 'SOP 4 for Norm C', 3, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (14, 'SOP-N3-05', 'SOP 5 for Norm C', 3, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (15, 'SOP-N4-01', 'SOP 1 for Norm D', 4, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (16, 'SOP-N4-02', 'SOP 2 for Norm D', 4, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (17, 'SOP-N4-03', 'SOP 3 for Norm D', 4, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (18, 'SOP-N4-04', 'SOP 4 for Norm D', 4, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (19, 'SOP-N6-01', 'SOP 1 for ASTM C42', 6, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (20, 'SOP-N6-02', 'SOP 2 for ASTM C42', 6, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (21, 'SOP-N6-03', 'SOP 3 for ASTM C42', 6, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (22, 'SOP-N6-04', 'SOP 4 for ASTM C42', 6, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (23, 'SOP-N5-01', 'SOP 1 for ASTM C39', 5, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (24, 'SOP-N5-02', 'SOP 2 for ASTM C39', 5, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (25, 'SOP-N5-03', 'SOP 3 for ASTM C39', 5, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (26, 'SOP-N5-04', 'SOP 4 for ASTM C39', 5, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (27, 'SOP-N5-05', 'SOP 5 for ASTM C39', 5, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (28, 'SOP-N7-01', 'SOP 1 for EPA Method 160.2', 7, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (29, 'SOP-N7-02', 'SOP 2 for EPA Method 160.2', 7, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (30, 'SOP-N7-03', 'SOP 3 for EPA Method 160.2', 7, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (31, 'SOP-N7-04', 'SOP 4 for EPA Method 160.2', 7, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (32, 'SOP-N7-05', 'SOP 5 for EPA Method 160.2', 7, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (33, 'SOP-N8-01', 'SOP 1 for USP <731> / EP 2.2.32', 8, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (34, 'SOP-N8-02', 'SOP 2 for USP <731> / EP 2.2.32', 8, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (35, 'SOP-N8-03', 'SOP 3 for USP <731> / EP 2.2.32', 8, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (36, 'SOP-N8-04', 'SOP 4 for USP <731> / EP 2.2.32', 8, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (37, 'SOP-N9-01', 'SOP 1 for ASTM D3549', 9, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (38, 'SOP-N9-02', 'SOP 2 for ASTM D3549', 9, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (39, 'SOP-N9-03', 'SOP 3 for ASTM D3549', 9, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (40, 'SOP-N9-04', 'SOP 4 for ASTM D3549', 9, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (41, 'SOP-N9-05', 'SOP 5 for ASTM D3549', 9, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (42, 'SOP-N10-01', 'SOP 1 for AASHTO T 166', 10, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (43, 'SOP-N10-02', 'SOP 2 for AASHTO T 166', 10, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (44, 'SOP-N10-03', 'SOP 3 for AASHTO T 166', 10, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (45, 'SOP-N10-04', 'SOP 4 for AASHTO T 166', 10, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (46, 'SOP-N11-01', 'SOP 1 for ASTM C136', 11, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (47, 'SOP-N11-02', 'SOP 2 for ASTM C136', 11, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (48, 'SOP-N11-03', 'SOP 3 for ASTM C136', 11, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (49, 'SOP-N11-04', 'SOP 4 for ASTM C136', 11, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (50, 'SOP-N11-05', 'SOP 5 for ASTM C136', 11, 0, '2026-04-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (51, 'SOP-N12-01', 'SOP 1 for AASHTO T 27', 12, 0, '2026-08-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (52, 'SOP-N12-02', 'SOP 2 for AASHTO T 27', 12, 0, '2026-07-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (53, 'SOP-N12-03', 'SOP 3 for AASHTO T 27', 12, 0, '2026-06-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (54, 'SOP-N12-04', 'SOP 4 for AASHTO T 27', 12, 0, '2026-05-03 23:41:34.840384+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (55, 'SOP-COD-001', 'Operational Procedure for COD Digestion Block', 13, 0, '2022-01-10 11:00:00+02');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (56, 'SOP-COD-002', 'Closed Reflux Titrimetric Method for Chemical Oxygen Demand', 13, 0, '2021-06-01 12:00:00+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (57, 'SOP-COD-003', 'Daily Standardization of Ferrous Ammonium Sulfate (FAS) Titrant', 13, 0, '2022-02-14 11:00:00+02');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (58, 'SOP-COD-004', 'Preparation and Certification of KHP Quality Control Standards', 13, 0, '2021-09-05 12:00:00+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (59, 'SOP-COD-005', 'Reagent Blank and Analytical Batch QC Validation Rules', 13, 0, '2022-05-18 12:00:00+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (60, 'SOP-ENV-001', 'Monitoring and Logging Ambient Temperature and Relative Humidity', 14, 0, '2020-04-10 12:00:00+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (61, 'SOP-ENV-002', 'Fume Hood Airflow Velocity Calibration and Maintenance Protocol', 14, 0, '2021-03-01 11:00:00+02');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (62, 'SOP-EQP-001', 'Equipment Calibration Schedule, Maintenance, and Metrological Traceability', 14, 0, '2020-11-12 11:00:00+02');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (63, 'SOP-QC-001', 'Estimation of Measurement Uncertainty in Titrimetric Analysis', 14, 0, '2021-08-20 12:00:00+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (64, 'SOP-DAT-001', 'Technical Records Integrity, Audit Trails, and LIMS Data Logging Rules', 14, 0, '2022-01-15 11:00:00+02');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (65, 'SOP-COD-006', 'Standard Operating Procedure for COD Digestion Block Operation', 13, 0, '2026-09-09 15:21:56.121192+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (66, 'SOP-COD-007', 'Standard Operating Procedure for Titrimetric COD Determination', 13, 0, '2026-09-09 15:21:56.121192+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (67, 'SOP-COD-008', 'Calibration and Maintenance of Digital Auto-Burettes', 13, 0, '2026-09-09 15:21:56.121192+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (68, 'SOP-COD-009', 'Analytical Balance Operation and Daily Check', 13, 0, '2026-09-09 15:21:56.121192+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (69, 'SOP-COD-010', 'Environmental Monitoring of Chemical Testing Laboratories', 13, 0, '2026-09-09 15:21:56.121192+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (70, 'SOP-COD-011', 'Preparation And Molarity Verification Of Cod Digestion Solution (K2Cr2O7)', 13, 0, '2026-09-16 21:36:40.546173+03');
INSERT INTO public.sops OVERRIDING SYSTEM VALUE VALUES (71, 'SOP-QC-P-6878', 'Determination of Phosphorus by Ammonium Molybdate Spectrometry (EN ISO 6878:2004)', 18, 10, '2026-11-19 15:25:37.417171+02');


--
-- Data for Name: spec_test_evals; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (27, 11, 3, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (28, 11, 3, 0, 58, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (29, 11, 3, 0, 101, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (33, 11, 4, 0, 789, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (34, 11, 4, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (35, 11, 4, 0, 1001, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (41, 11, 28, 0, 35, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (42, 11, 28, 0, 50, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (43, 11, 28, 0, 75, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (44, 11, 28, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (45, 11, 28, 0, 101, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (46, 11, 37, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (47, 11, 37, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (48, 11, 37, 0, 273, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (49, 11, 37, 0, 500, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (50, 11, 37, 0, 501, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (56, 11, 38, 0, 1, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (57, 11, 38, 0, 2, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (58, 11, 38, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (59, 11, 38, 0, 4, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (60, 11, 38, 0, 5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (87, 3, 1, 0, 10, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (88, 3, 1, 0, 11, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (89, 3, 1, 0, 99, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (90, 3, 3, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (91, 3, 3, 0, 999, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (92, 3, 3, 0, 1001, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (93, 3, 3, 0, 527, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (94, 3, 4, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (95, 3, 4, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (96, 3, 4, 0, 101, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (97, 3, 4, 0, 8787, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (98, 3, 4, 0, 2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (99, 2, 1, 0, 10, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (100, 2, 1, 0, 5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (101, 2, 1, 0, 11, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (102, 2, 1, 0, 457, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (103, 2, 2, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (104, 2, 2, 0, 1001, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (105, 2, 2, 0, 999, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (106, 2, 2, 0, 142, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (107, 2, 3, 0, 10, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (108, 2, 3, 0, 11, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (109, 2, 3, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (110, 2, 3, 0, 999, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (111, 2, 3, 0, 145, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (112, 2, 4, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (113, 2, 4, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (114, 2, 4, 0, 101, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (115, 2, 4, 0, 45, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (116, 2, 4, 0, 145, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (117, 1, 1, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (118, 1, 1, 0, 999, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (119, 1, 1, 0, 458, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (120, 1, 1, 0, 1254, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (121, 1, 2, 0, 10, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (122, 1, 2, 0, 9, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (123, 1, 2, 0, 11, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (124, 1, 2, 0, 125, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (125, 1, 2, 0, 3, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (126, 1, 3, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (127, 1, 3, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (128, 1, 3, 0, 101, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (129, 1, 3, 0, 55, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (130, 1, 3, 0, 148, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (145, 16, 1, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (146, 16, 1, 0, 999, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (147, 16, 1, 0, 458, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (148, 16, 1, 0, 1254, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (149, 16, 2, 0, 10, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (150, 16, 2, 0, 9, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (151, 16, 2, 0, 11, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (152, 16, 2, 0, 125, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (153, 16, 2, 0, 3, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (154, 16, 3, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (155, 16, 3, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (156, 16, 3, 0, 101, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (157, 16, 3, 0, 55, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (158, 16, 3, 0, 148, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (159, 17, 3, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (160, 17, 3, 0, 58, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (161, 17, 3, 0, 101, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (162, 17, 4, 0, 789, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (163, 17, 4, 0, 1000, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (164, 17, 4, 0, 1001, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (165, 17, 28, 0, 35, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (166, 17, 28, 0, 50, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (167, 17, 28, 0, 75, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (168, 17, 28, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (169, 17, 28, 0, 101, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (170, 17, 37, 0, 100, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (171, 17, 37, 0, 99, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (172, 17, 37, 0, 273, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (173, 17, 37, 0, 500, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (174, 17, 37, 0, 501, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (175, 17, 38, 0, 1, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (176, 17, 38, 0, 2, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (177, 17, 38, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (178, 17, 38, 0, 4, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (179, 17, 38, 0, 5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (180, 18, 51, 0, 38, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (181, 18, 51, 0, 40, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (182, 18, 51, 0, 43, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (206, 18, 52, 0, 2.2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (207, 18, 52, 0, 2.1, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (208, 18, 52, 0, 2, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (209, 18, 52, 0, 1.8, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (210, 18, 52, 0, 1.75, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (211, 18, 52, 0, 1.72, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (212, 19, 55, 0, 25, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (213, 19, 55, 0, 30, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (214, 19, 55, 0, 35, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (215, 19, 56, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (216, 19, 56, 0, 5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (217, 19, 56, 0, 5.5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (223, 19, 57, 0, 2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (224, 19, 57, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (225, 19, 57, 0, 4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (226, 19, 57, 0, 20, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (227, 19, 57, 0, 22, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (236, 20, 64, 0, 0.048, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (237, 20, 64, 0, 0.05, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (238, 20, 64, 0, 0.054, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (239, 20, 63, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (240, 20, 63, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (241, 20, 63, 0, 0.52, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (242, 20, 62, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (243, 20, 62, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (244, 20, 62, 0, 0.53, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (245, 20, 65, 0, 2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (246, 20, 65, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (247, 20, 65, 0, 4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (248, 20, 65, 0, 5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (249, 20, 65, 0, 6, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (250, 21, 66, 0, 43, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (251, 21, 66, 0, 45, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (252, 21, 66, 0, 45.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (258, 21, 73, 0, 0, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (259, 21, 73, 0, 1.45, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (263, 21, 75, 0, 2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (264, 21, 75, 0, 3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (265, 21, 75, 0, 4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (266, 21, 76, 0, 91.5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (267, 21, 76, 0, 92, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (268, 21, 76, 0, 93.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (269, 21, 76, 0, 97, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (270, 21, 76, 0, 97.4, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (271, 21, 74, 0, 0.65, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (272, 21, 74, 0, 1.3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (273, 21, 74, 0, 1.35, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (274, 21, 72, 0, 49.5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (275, 21, 72, 0, 50, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (276, 21, 72, 0, 50.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (277, 22, 78, 0, 4500, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (278, 22, 78, 0, 5000, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (279, 22, 78, 0, 5050, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (280, 22, 91, 0, 95, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (281, 22, 91, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (282, 22, 92, 0, 85, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (283, 22, 92, 0, 90, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (284, 22, 92, 0, 95, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (285, 22, 92, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (286, 22, 93, 0, 35, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (287, 22, 93, 0, 40, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (288, 22, 93, 0, 45, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (289, 22, 93, 0, 65, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (290, 22, 93, 0, 70, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (291, 22, 94, 0, 12, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (292, 22, 94, 0, 15, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (293, 22, 94, 0, 20, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (294, 22, 94, 0, 35, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (295, 22, 94, 0, 42, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (296, 22, 95, 0, 1.7, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (297, 22, 95, 0, 2, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (298, 22, 95, 0, 8, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (299, 22, 95, 0, 12, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (300, 22, 95, 0, 12.5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (301, 22, 96, 0, 0.28, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (302, 22, 96, 0, 0.3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (303, 22, 96, 0, 0.32, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (304, 23, 112, 0, 0.094, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (305, 23, 112, 0, 0.095, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (306, 23, 112, 0, 0.1001, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (307, 23, 112, 0, 0.105, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (308, 23, 112, 0, 0.1051, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (309, 24, 135, 0, 0.04116, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (310, 24, 135, 0, 0.04117, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (311, 24, 135, 0, 0.0412, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (312, 24, 135, 0, 0.04217, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (313, 24, 135, 0, 0.04218, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (317, 25, 105, 0, 124.8, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (318, 25, 105, 0, 125, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (319, 25, 105, 0, 125.2, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (329, 26, 51, 0, 38, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (330, 26, 51, 0, 40, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (331, 26, 51, 0, 43, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (332, 27, 55, 0, 25, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (333, 27, 55, 0, 30, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (334, 27, 55, 0, 35, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (343, 28, 64, 0, 0.048, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (344, 28, 64, 0, 0.05, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (345, 28, 64, 0, 0.054, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (346, 28, 63, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (347, 28, 63, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (348, 28, 63, 0, 0.52, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (349, 28, 62, 0, 0.4, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (350, 28, 62, 0, 0.5, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (351, 28, 62, 0, 0.53, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (362, 29, 149, 0, 0.094, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (363, 29, 149, 0, 0.095, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (364, 29, 149, 0, 0.1001, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (365, 29, 149, 0, 0.105, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (366, 29, 149, 0, 0.1051, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (367, 30, 156, 0, 0.08, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (368, 30, 156, 0, 0.1, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (369, 30, 156, 0, 0.12, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (370, 31, 157, 0, 5.8, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (371, 31, 157, 0, 6, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (372, 31, 157, 0, 6.1, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (378, 32, 155, 0, 0.0244, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (379, 32, 155, 0, 0.0245, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (380, 32, 155, 0, 0.025, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (381, 32, 155, 0, 0.0255, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (382, 32, 155, 0, 0.0256, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (411, 33, 78, 0, 4500, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (412, 33, 78, 0, 5000, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (413, 33, 78, 0, 5050, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (414, 33, 173, 0, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (415, 33, 173, 0, 95, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (416, 33, 173, 1, 85, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (417, 33, 173, 1, 90, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (418, 33, 173, 1, 95, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (419, 33, 173, 1, 100, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (420, 33, 173, 2, 40, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (421, 33, 173, 2, 45, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (422, 33, 173, 2, 65, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (423, 33, 173, 2, 35, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (424, 33, 173, 2, 70, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (430, 33, 173, 3, 42, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (431, 33, 173, 3, 20, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (432, 33, 173, 3, 15, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (433, 33, 173, 3, 12, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (434, 33, 173, 3, 35, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (435, 33, 173, 4, 2, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (436, 33, 173, 4, 1.7, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (437, 33, 173, 4, 8, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (438, 33, 173, 4, 12.5, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (439, 33, 173, 4, 12, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (440, 33, 96, 0, 0.32, 0, 0, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (441, 33, 96, 0, 0.3, 1, 1, true, NULL);
INSERT INTO public.spec_test_evals OVERRIDING SYSTEM VALUE VALUES (442, 33, 96, 0, 0.28, 1, 1, true, NULL);


--
-- Data for Name: spec_tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.spec_tests VALUES (2, 1, 0, '[value] > 10', '> 10', false, 2);
INSERT INTO public.spec_tests VALUES (2, 2, 0, '[value] < 1000', '< 1000', false, 1);
INSERT INTO public.spec_tests VALUES (2, 3, 0, '[value] > 10 && [value] < 1000', '> 10 and < 1000', false, 1);
INSERT INTO public.spec_tests VALUES (2, 4, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (1, 2, 0, '[value] > 10', '> 10', false, 2);
INSERT INTO public.spec_tests VALUES (1, 1, 0, '[value] < 1000', '< 1000', false, 1);
INSERT INTO public.spec_tests VALUES (1, 3, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (3, 1, 0, '[value] > 10', '> 10', false, 1);
INSERT INTO public.spec_tests VALUES (3, 3, 0, '[value] < 1000', '< 1000', false, 1);
INSERT INTO public.spec_tests VALUES (3, 4, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (11, 3, 0, '[value] > 100', '> 100', false, 2);
INSERT INTO public.spec_tests VALUES (11, 4, 0, '[value] < 1000', '< 1000', false, 3);
INSERT INTO public.spec_tests VALUES (11, 28, 0, '[value] <= 50 || [value] > 100', '<= 50 or > 100', false, 1);
INSERT INTO public.spec_tests VALUES (11, 37, 0, '[value] > 100 && [value] <= 500', '> 100 and <= 500', false, 1);
INSERT INTO public.spec_tests VALUES (11, 38, 0, '[value] == 2 || [value] == 3 // Item KB or Item KC', '''Item KB'' or ''Item KC''', false, 1);
INSERT INTO public.spec_tests VALUES (16, 1, 0, '[value] < 1000', '< 1000', false, 1);
INSERT INTO public.spec_tests VALUES (16, 2, 0, '[value] > 10', '> 10', false, 2);
INSERT INTO public.spec_tests VALUES (16, 3, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (17, 3, 0, '[value] > 100', '> 100', false, 2);
INSERT INTO public.spec_tests VALUES (17, 4, 0, '[value] < 1000', '< 1000', false, 3);
INSERT INTO public.spec_tests VALUES (17, 28, 0, '[value] <= 50 || [value] > 100', '<= 50 or > 100', false, 1);
INSERT INTO public.spec_tests VALUES (17, 37, 0, '[value] > 100 && [value] <= 500', '> 100 and <= 500', false, 1);
INSERT INTO public.spec_tests VALUES (17, 38, 0, '[value] == 2 || [value] == 3 // Item KB or Item KC', '''Item KB'' or ''Item KC''', false, 1);
INSERT INTO public.spec_tests VALUES (18, 51, 0, '[value] >= 40', '>= 40', false, 1);
INSERT INTO public.spec_tests VALUES (18, 52, 0, '[value] >= 1.75 && [value] <= 2.10', '>= 1.75 and <= 2.10', false, 1);
INSERT INTO public.spec_tests VALUES (19, 55, 0, '[value] <= 30', '<= 30', false, 1);
INSERT INTO public.spec_tests VALUES (19, 56, 0, '[value] <= 5', '<= 5', false, 1);
INSERT INTO public.spec_tests VALUES (19, 57, 0, '[value] >= 3 && [value] <= 20', '>= 3 and <= 20', false, 1);
INSERT INTO public.spec_tests VALUES (20, 64, 0, '[value] <= 0.050', '<= 0.050', false, 1);
INSERT INTO public.spec_tests VALUES (20, 63, 0, '[value] <= 0.50', '<= 0.50', false, 1);
INSERT INTO public.spec_tests VALUES (20, 62, 0, '[value] <= 0.50', '<= 0.50', false, 1);
INSERT INTO public.spec_tests VALUES (20, 65, 0, '[value] >= 3 && [value] <= 5', '>= 3 and <= 5', false, 1);
INSERT INTO public.spec_tests VALUES (21, 66, 0, '[value] >= 45.0', '>= 45.0', false, 1);
INSERT INTO public.spec_tests VALUES (21, 73, 0, '[value] >= 0', '>= 0', false, 1);
INSERT INTO public.spec_tests VALUES (21, 75, 0, '[value] >= 3', '>= 3', false, 1);
INSERT INTO public.spec_tests VALUES (21, 76, 0, '[value] >= 92.0 && [value] <= 97.0', '>= 92.0 and <= 97.0', false, 1);
INSERT INTO public.spec_tests VALUES (21, 74, 0, '[value] <= 1.30', '<= 1.30', false, 1);
INSERT INTO public.spec_tests VALUES (21, 72, 0, '[value] >= 50.0', '>= 50.0', false, 1);
INSERT INTO public.spec_tests VALUES (22, 78, 0, '[value] >= 5000.0', '>= 5000.0', false, 1);
INSERT INTO public.spec_tests VALUES (22, 91, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (22, 92, 0, '[value] >= 90 && [value] <= 100', '>= 90 and <= 100', false, 1);
INSERT INTO public.spec_tests VALUES (22, 93, 0, '[value] >= 40 && [value] <= 65', '>= 40 and <= 65', false, 1);
INSERT INTO public.spec_tests VALUES (22, 94, 0, '[value] >= 15 && [value] <= 35', '>= 15 and <= 35', false, 1);
INSERT INTO public.spec_tests VALUES (22, 95, 0, '[value] >= 2.0 && [value] <= 12.0', '>= 2.0 and <= 12.0', false, 1);
INSERT INTO public.spec_tests VALUES (22, 96, 0, '[value] <= 0.30', '<= 0.30', false, 1);
INSERT INTO public.spec_tests VALUES (23, 112, 0, '[value] >= 0.0950 && [value] <= 0.1050', '>= 0.0950 and <= 0.1050', false, 1);
INSERT INTO public.spec_tests VALUES (24, 135, 0, '[value] >= 0.04117 && [value] <= 0.04217', '>= 0.04117 and <= 0.04217', false, 1);
INSERT INTO public.spec_tests VALUES (25, 105, 0, '[value] <= 125.0', '<= 125.0', false, 1);
INSERT INTO public.spec_tests VALUES (26, 51, 0, '[value] >= 40.0', '>= 40.0', false, 1);
INSERT INTO public.spec_tests VALUES (27, 55, 0, '[value] <= 30', '<= 30', false, 1);
INSERT INTO public.spec_tests VALUES (28, 62, 0, '[value] <= 0.50', '<= 0.50', false, 1);
INSERT INTO public.spec_tests VALUES (28, 63, 0, '[value] <= 0.50', '<= 0.50', false, 1);
INSERT INTO public.spec_tests VALUES (28, 64, 0, '[value] <= 0.050', '<= 0.050', false, 1);
INSERT INTO public.spec_tests VALUES (29, 149, 0, '[value] >= 0.0950 && [value] <= 0.1050', '>= 0.0950 and <= 0.1050', false, 1);
INSERT INTO public.spec_tests VALUES (30, 156, 0, '[value] <= 0.10', '<= 0.10', false, 1);
INSERT INTO public.spec_tests VALUES (31, 157, 0, '[value] >= 6.00', '>= 6.00', false, 1);
INSERT INTO public.spec_tests VALUES (32, 155, 0, '[value] >= 0.0245 && [value] <= 0.0255', '>= 0.0245 and <= 0.0255', false, 1);
INSERT INTO public.spec_tests VALUES (33, 78, 0, '[value] >= 5000.0', '>= 5000.0', false, 1);
INSERT INTO public.spec_tests VALUES (33, 96, 0, '[value] <= 0.30', '<= 0.30', false, 1);
INSERT INTO public.spec_tests VALUES (33, 173, 0, '[value] == 100', '== 100', false, 1);
INSERT INTO public.spec_tests VALUES (33, 173, 1, '[value] >= 90 && [value] <= 100', '>= 90 and <= 100', false, 1);
INSERT INTO public.spec_tests VALUES (33, 173, 2, '[value] >= 40 && [value] <= 65', '>= 40 and <= 65', false, 1);
INSERT INTO public.spec_tests VALUES (33, 173, 3, '[value] >= 15 && [value] <= 35', '>= 15 and <= 35', false, 1);
INSERT INTO public.spec_tests VALUES (33, 173, 4, '[value] >= 2.0 && [value] <= 12.0', '>= 2.0 and <= 12.0', false, 1);


--
-- Data for Name: specs; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (1, 3, true, 1, '2025-12-29 18:48:38.884957+02', '- Blanditiis iure ducimus harum facere quidem
- Consequuntur iusto optio impedit iusto nihil quia
- A  hic laboriosam quod consectetur', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (2, 1, true, 1, '2025-12-29 18:45:15.130498+02', '- Quae sit nobis quisquam laudantium reprehenderit
- Eligendi et provident neque natus', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (3, 2, true, 1, '2025-12-29 18:36:47.186175+02', '- Doloremque beatae quos
- Vel cum aliquid deserunt tempore', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (11, 5, true, 1, '2025-12-29 18:21:09.946285+02', 'Voluptatum voluptates laboriosam vel cum quidem.
Perferendis praesentium accusamus mollitia quibusdam praesentium fugiat natus.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (16, 3, false, 1, '2025-12-29 18:49:21.202506+02', 'Repudiandae neque officiis #1', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (17, 5, false, 1, '2025-12-29 18:51:02.864669+02', 'Asperiores accusamus quisquam #11', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (21, 25, true, 1, '2026-07-11 23:01:14.117198+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (24, 32, true, 1, '2026-09-16 22:23:44.233063+03', 'Consequuntur iusto optio impedit iusto nihil quia
', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (25, 40, true, 1, '2026-09-17 15:12:16.436238+03', 'Sunt saepe veniam recusandae ex fuga id', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (18, 22, true, 1, '2026-07-06 17:51:06.009122+03', 'Consequuntur iusto optio impedit iusto nihil quia', NULL, true, 1, '2026-10-10 12:24:25.782325+03', 'Replaced by new spec #26');
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (26, 22, true, 1, '2026-10-10 12:24:25.782476+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', 18, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (19, 23, true, 1, '2026-07-07 19:56:07.427749+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, true, 1, '2026-10-10 13:16:28.591837+03', 'Replaced by new spec #27');
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (27, 23, true, 1, '2026-10-10 13:16:28.591843+03', 'Excepturi beatae quibusdam', 19, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (20, 24, true, 1, '2026-07-09 18:51:21.375693+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', NULL, true, 1, '2026-10-10 13:54:59.846484+03', 'Replaced by new spec #28');
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (28, 24, true, 1, '2026-10-10 13:54:59.846723+03', 'Officia dignissimos tempora commodi est sunt saepe veniam recusandae ex fuga id', 20, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (23, 27, true, 1, '2026-09-12 18:19:50.101784+03', 'Qui quis eum blanditiis accusantium accusamus.', NULL, true, 1, '2026-10-10 16:17:17.462609+03', 'Replaced by new spec #29');
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (29, 27, true, 1, '2026-10-10 16:17:17.462752+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', 23, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (30, 61, true, 1, '2026-10-14 20:16:32.231173+03', 'Nullam varius, turpis et commodo pharetra, est eros bibendum elit, nec luctus magna felis sollicitudin mauris.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (31, 62, true, 1, '2026-10-14 20:31:52.380848+03', 'Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (32, 54, true, 1, '2026-10-14 20:36:06.071601+03', 'Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', NULL, false, NULL, NULL, NULL);
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (22, 26, true, 1, '2026-07-17 21:44:10.365097+03', 'Occaecati iusto explicabo excepturi beatae quibusdam', NULL, true, 1, '2026-12-18 22:57:14.132562+02', 'Replaced by new spec #33');
INSERT INTO public.specs OVERRIDING SYSTEM VALUE VALUES (33, 26, true, 1, '2026-12-18 22:57:14.132697+02', 'Vivamus vel nulla eget eros elementum pellentesque. Quisque porta vulputate erat.', 22, false, NULL, NULL, NULL);


--
-- Data for Name: test_equipments; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.test_equipments VALUES (50, 1);
INSERT INTO public.test_equipments VALUES (54, 4);
INSERT INTO public.test_equipments VALUES (54, 6);
INSERT INTO public.test_equipments VALUES (59, 4);
INSERT INTO public.test_equipments VALUES (60, 4);
INSERT INTO public.test_equipments VALUES (61, 2);
INSERT INTO public.test_equipments VALUES (61, 4);
INSERT INTO public.test_equipments VALUES (66, 7);
INSERT INTO public.test_equipments VALUES (67, 5);
INSERT INTO public.test_equipments VALUES (67, 6);
INSERT INTO public.test_equipments VALUES (68, 5);
INSERT INTO public.test_equipments VALUES (68, 6);
INSERT INTO public.test_equipments VALUES (69, 5);
INSERT INTO public.test_equipments VALUES (69, 9);
INSERT INTO public.test_equipments VALUES (46, 10);
INSERT INTO public.test_equipments VALUES (47, 10);
INSERT INTO public.test_equipments VALUES (48, 10);
INSERT INTO public.test_equipments VALUES (49, 10);
INSERT INTO public.test_equipments VALUES (50, 12);
INSERT INTO public.test_equipments VALUES (78, 5);
INSERT INTO public.test_equipments VALUES (79, 3);
INSERT INTO public.test_equipments VALUES (79, 5);
INSERT INTO public.test_equipments VALUES (80, 3);
INSERT INTO public.test_equipments VALUES (80, 5);
INSERT INTO public.test_equipments VALUES (81, 3);
INSERT INTO public.test_equipments VALUES (81, 5);
INSERT INTO public.test_equipments VALUES (82, 3);
INSERT INTO public.test_equipments VALUES (82, 5);
INSERT INTO public.test_equipments VALUES (83, 3);
INSERT INTO public.test_equipments VALUES (83, 5);
INSERT INTO public.test_equipments VALUES (84, 3);
INSERT INTO public.test_equipments VALUES (84, 5);
INSERT INTO public.test_equipments VALUES (79, 13);
INSERT INTO public.test_equipments VALUES (79, 14);
INSERT INTO public.test_equipments VALUES (79, 15);
INSERT INTO public.test_equipments VALUES (80, 13);
INSERT INTO public.test_equipments VALUES (80, 14);
INSERT INTO public.test_equipments VALUES (80, 15);
INSERT INTO public.test_equipments VALUES (81, 13);
INSERT INTO public.test_equipments VALUES (81, 14);
INSERT INTO public.test_equipments VALUES (81, 15);
INSERT INTO public.test_equipments VALUES (82, 13);
INSERT INTO public.test_equipments VALUES (82, 14);
INSERT INTO public.test_equipments VALUES (82, 15);
INSERT INTO public.test_equipments VALUES (83, 13);
INSERT INTO public.test_equipments VALUES (83, 14);
INSERT INTO public.test_equipments VALUES (83, 15);
INSERT INTO public.test_equipments VALUES (84, 13);
INSERT INTO public.test_equipments VALUES (84, 14);
INSERT INTO public.test_equipments VALUES (84, 15);
INSERT INTO public.test_equipments VALUES (102, 19);
INSERT INTO public.test_equipments VALUES (103, 19);
INSERT INTO public.test_equipments VALUES (104, 20);
INSERT INTO public.test_equipments VALUES (105, 16);
INSERT INTO public.test_equipments VALUES (105, 17);
INSERT INTO public.test_equipments VALUES (105, 18);
INSERT INTO public.test_equipments VALUES (115, 4);
INSERT INTO public.test_equipments VALUES (115, 23);
INSERT INTO public.test_equipments VALUES (109, 23);
INSERT INTO public.test_equipments VALUES (110, 23);
INSERT INTO public.test_equipments VALUES (118, 24);
INSERT INTO public.test_equipments VALUES (119, 24);
INSERT INTO public.test_equipments VALUES (120, 25);
INSERT INTO public.test_equipments VALUES (119, 23);
INSERT INTO public.test_equipments VALUES (121, 26);
INSERT INTO public.test_equipments VALUES (122, 27);
INSERT INTO public.test_equipments VALUES (123, 26);
INSERT INTO public.test_equipments VALUES (124, 26);
INSERT INTO public.test_equipments VALUES (138, 17);
INSERT INTO public.test_equipments VALUES (139, 17);
INSERT INTO public.test_equipments VALUES (140, 17);
INSERT INTO public.test_equipments VALUES (137, 16);
INSERT INTO public.test_equipments VALUES (51, 11);
INSERT INTO public.test_equipments VALUES (54, 28);
INSERT INTO public.test_equipments VALUES (53, 25);
INSERT INTO public.test_equipments VALUES (53, 27);
INSERT INTO public.test_equipments VALUES (156, 33);
INSERT INTO public.test_equipments VALUES (153, 32);
INSERT INTO public.test_equipments VALUES (152, 33);
INSERT INTO public.test_equipments VALUES (154, 32);
INSERT INTO public.test_equipments VALUES (152, 18);
INSERT INTO public.test_equipments VALUES (159, 34);
INSERT INTO public.test_equipments VALUES (160, 34);
INSERT INTO public.test_equipments VALUES (158, 18);
INSERT INTO public.test_equipments VALUES (158, 27);
INSERT INTO public.test_equipments VALUES (158, 35);
INSERT INTO public.test_equipments VALUES (158, 36);
INSERT INTO public.test_equipments VALUES (164, 37);
INSERT INTO public.test_equipments VALUES (164, 38);
INSERT INTO public.test_equipments VALUES (164, 39);
INSERT INTO public.test_equipments VALUES (164, 40);
INSERT INTO public.test_equipments VALUES (164, 41);
INSERT INTO public.test_equipments VALUES (168, 37);
INSERT INTO public.test_equipments VALUES (168, 38);
INSERT INTO public.test_equipments VALUES (168, 39);
INSERT INTO public.test_equipments VALUES (169, 37);
INSERT INTO public.test_equipments VALUES (169, 38);


--
-- Data for Name: test_reagents; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.test_reagents VALUES (115, 28);
INSERT INTO public.test_reagents VALUES (110, 28);
INSERT INTO public.test_reagents VALUES (110, 31);
INSERT INTO public.test_reagents VALUES (109, 28);
INSERT INTO public.test_reagents VALUES (109, 29);
INSERT INTO public.test_reagents VALUES (109, 30);
INSERT INTO public.test_reagents VALUES (109, 31);
INSERT INTO public.test_reagents VALUES (119, 28);
INSERT INTO public.test_reagents VALUES (121, 27);
INSERT INTO public.test_reagents VALUES (122, 28);
INSERT INTO public.test_reagents VALUES (122, 29);
INSERT INTO public.test_reagents VALUES (122, 30);
INSERT INTO public.test_reagents VALUES (122, 36);
INSERT INTO public.test_reagents VALUES (122, 38);
INSERT INTO public.test_reagents VALUES (122, 39);
INSERT INTO public.test_reagents VALUES (123, 27);
INSERT INTO public.test_reagents VALUES (124, 27);
INSERT INTO public.test_reagents VALUES (137, 34);
INSERT INTO public.test_reagents VALUES (137, 35);
INSERT INTO public.test_reagents VALUES (138, 27);
INSERT INTO public.test_reagents VALUES (138, 35);
INSERT INTO public.test_reagents VALUES (139, 27);
INSERT INTO public.test_reagents VALUES (140, 27);
INSERT INTO public.test_reagents VALUES (140, 34);
INSERT INTO public.test_reagents VALUES (137, 33);
INSERT INTO public.test_reagents VALUES (137, 32);
INSERT INTO public.test_reagents VALUES (141, 27);
INSERT INTO public.test_reagents VALUES (156, 61);
INSERT INTO public.test_reagents VALUES (153, 54);
INSERT INTO public.test_reagents VALUES (154, 54);
INSERT INTO public.test_reagents VALUES (152, 29);
INSERT INTO public.test_reagents VALUES (152, 48);
INSERT INTO public.test_reagents VALUES (152, 56);
INSERT INTO public.test_reagents VALUES (152, 50);
INSERT INTO public.test_reagents VALUES (159, 54);
INSERT INTO public.test_reagents VALUES (160, 54);
INSERT INTO public.test_reagents VALUES (158, 29);
INSERT INTO public.test_reagents VALUES (158, 56);
INSERT INTO public.test_reagents VALUES (158, 58);
INSERT INTO public.test_reagents VALUES (158, 60);
INSERT INTO public.test_reagents VALUES (164, 29);
INSERT INTO public.test_reagents VALUES (164, 31);
INSERT INTO public.test_reagents VALUES (164, 51);
INSERT INTO public.test_reagents VALUES (164, 73);
INSERT INTO public.test_reagents VALUES (164, 74);
INSERT INTO public.test_reagents VALUES (164, 75);
INSERT INTO public.test_reagents VALUES (164, 76);
INSERT INTO public.test_reagents VALUES (164, 77);
INSERT INTO public.test_reagents VALUES (164, 78);
INSERT INTO public.test_reagents VALUES (164, 79);
INSERT INTO public.test_reagents VALUES (164, 80);
INSERT INTO public.test_reagents VALUES (164, 81);
INSERT INTO public.test_reagents VALUES (164, 82);
INSERT INTO public.test_reagents VALUES (168, 29);
INSERT INTO public.test_reagents VALUES (168, 31);
INSERT INTO public.test_reagents VALUES (168, 73);
INSERT INTO public.test_reagents VALUES (168, 74);
INSERT INTO public.test_reagents VALUES (168, 75);
INSERT INTO public.test_reagents VALUES (168, 76);
INSERT INTO public.test_reagents VALUES (168, 77);
INSERT INTO public.test_reagents VALUES (168, 78);
INSERT INTO public.test_reagents VALUES (168, 79);
INSERT INTO public.test_reagents VALUES (168, 80);
INSERT INTO public.test_reagents VALUES (168, 81);
INSERT INTO public.test_reagents VALUES (168, 82);
INSERT INTO public.test_reagents VALUES (169, 31);
INSERT INTO public.test_reagents VALUES (169, 80);
INSERT INTO public.test_reagents VALUES (169, 81);


--
-- Data for Name: test_structure_types; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.test_structure_types VALUES (1, 'scalar');
INSERT INTO public.test_structure_types VALUES (2, 'array');
INSERT INTO public.test_structure_types VALUES (3, 'dictionary');


--
-- Data for Name: test_values; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.test_values VALUES (120, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (151, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (119, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (20, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (82, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (25, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (26, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (137, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (168, 0, '', NULL, 2, NULL, 24, NULL, NULL);
INSERT INTO public.test_values VALUES (136, 0, '', NULL, 2, NULL, 22, NULL, NULL);
INSERT INTO public.test_values VALUES (27, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (149, 0, '', NULL, 2, NULL, 21, 3.00, 2.0);
INSERT INTO public.test_values VALUES (93, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (11, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (135, 0, '', NULL, 2, NULL, 21, 3.00, 2.0);
INSERT INTO public.test_values VALUES (39, 0, '', NULL, 4, '{"Item GEA","Item GEB","Item GEC"}', NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (131, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (17, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (66, 0, '', NULL, 2, NULL, 11, 3.00, 2.0);
INSERT INTO public.test_values VALUES (160, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (89, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (109, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (57, 0, '', NULL, 1, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (31, 0, '', NULL, 2, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (12, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (10, 0, '', NULL, 3, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (18, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (146, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (139, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (143, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (167, 0, '', NULL, 2, NULL, 24, NULL, NULL);
INSERT INTO public.test_values VALUES (64, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (145, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (104, 0, '', NULL, 2, NULL, 18, NULL, NULL);
INSERT INTO public.test_values VALUES (163, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (102, 0, '', NULL, 2, NULL, 16, NULL, NULL);
INSERT INTO public.test_values VALUES (2, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (72, 0, '', NULL, 2, NULL, 11, 3.00, 2.0);
INSERT INTO public.test_values VALUES (47, 0, '', NULL, 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (46, 0, '', NULL, 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (83, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (15, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (77, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (125, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (140, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (153, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (73, 0, '', NULL, 2, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (40, 0, '', NULL, 3, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (56, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (123, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (13, 0, '', NULL, 4, '{"Item BA","Item BB"}', 2, NULL, NULL);
INSERT INTO public.test_values VALUES (91, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (165, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (21, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (152, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (5, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (112, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (96, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (107, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (108, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (19, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (65, 0, '', NULL, 1, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (52, 0, '', NULL, 2, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (37, 0, '', NULL, 2, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (85, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (164, 0, '', NULL, 2, NULL, 15, 4.50, 2.0);
INSERT INTO public.test_values VALUES (78, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (133, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (158, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (113, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (24, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (55, 0, '', NULL, 2, NULL, 15, 3.00, 2.0);
INSERT INTO public.test_values VALUES (68, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (38, 0, '', NULL, 4, '{"Item KA","Item KB","Item KC","Item KD","Item KE"}', NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (128, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (129, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (8, 0, '', NULL, 4, '{"Item AA","Item AB","Item AC","Item AD","Item AE"}', 2, NULL, NULL);
INSERT INTO public.test_values VALUES (80, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (110, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (48, 0, '', NULL, 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (28, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (94, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (162, 0, '', NULL, 1, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (30, 0, '', NULL, 2, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (95, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (122, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (62, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (127, 0, '', NULL, 2, NULL, 22, NULL, NULL);
INSERT INTO public.test_values VALUES (117, 0, '', NULL, 1, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (155, 0, '', NULL, 2, NULL, 22, NULL, NULL);
INSERT INTO public.test_values VALUES (114, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (156, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (126, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (132, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (67, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (50, 0, '', NULL, 2, NULL, 12, NULL, NULL);
INSERT INTO public.test_values VALUES (51, 0, '', NULL, 2, NULL, 13, 3.00, 2.0);
INSERT INTO public.test_values VALUES (76, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (69, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (81, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (79, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (42, 0, '', NULL, 3, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (90, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (59, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (116, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (84, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (74, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (6, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (29, 0, '', NULL, 2, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (159, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (41, 0, '', NULL, 3, NULL, 10, 3.00, 2.0);
INSERT INTO public.test_values VALUES (141, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (138, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (16, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (54, 0, '', NULL, 2, NULL, 14, NULL, NULL);
INSERT INTO public.test_values VALUES (103, 0, '', NULL, 2, NULL, 17, NULL, NULL);
INSERT INTO public.test_values VALUES (115, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (148, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (36, 0, '', NULL, 2, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (4, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (53, 0, '', NULL, 2, NULL, 3, NULL, NULL);
INSERT INTO public.test_values VALUES (92, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (23, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (44, 0, '', NULL, 4, '{"Item ME1","Item ME2","Item ME3","Item ME4","Item ME5"}', 2, NULL, NULL);
INSERT INTO public.test_values VALUES (58, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (1, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (111, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (86, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (49, 0, '', NULL, 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (22, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (45, 0, '', NULL, 4, '{"Item MAE1","Item MAE2","Item MAE3","Item MAE4","Item MAE5"}', 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (60, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (105, 0, '', NULL, 2, NULL, 15, 3.00, 2.0);
INSERT INTO public.test_values VALUES (75, 0, '', NULL, 1, NULL, NULL, 3.00, 2.0);
INSERT INTO public.test_values VALUES (124, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (43, 0, '', NULL, 3, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (166, 0, '', NULL, 2, NULL, 23, NULL, NULL);
INSERT INTO public.test_values VALUES (3, 0, '', NULL, 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (61, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (87, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (169, 0, '', NULL, 2, NULL, 24, NULL, NULL);
INSERT INTO public.test_values VALUES (14, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (147, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (121, 0, '', NULL, 2, NULL, 21, NULL, NULL);
INSERT INTO public.test_values VALUES (161, 0, '', NULL, 2, NULL, 9, NULL, NULL);
INSERT INTO public.test_values VALUES (157, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (154, 0, '', NULL, 2, NULL, 4, NULL, NULL);
INSERT INTO public.test_values VALUES (150, 0, '', NULL, 2, NULL, 22, NULL, NULL);
INSERT INTO public.test_values VALUES (63, 0, '', NULL, 2, NULL, 9, 3.00, 2.0);
INSERT INTO public.test_values VALUES (9, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (118, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (88, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (130, 0, '', NULL, 2, NULL, NULL, NULL, NULL);
INSERT INTO public.test_values VALUES (144, 0, '', NULL, 2, NULL, 15, NULL, NULL);
INSERT INTO public.test_values VALUES (7, 0, '', NULL, 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (170, 0, 'd1', 'Diameter 1', 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (170, 1, 'd2', 'Diameter 2', 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (170, 2, 'h1', 'Height 1', 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (170, 3, 'h2', 'Height 2', 2, NULL, 11, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 0, 'inch_1', '1 inch', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 1, 'inch_3_4', '3/4 inch', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 2, 'no_4', 'No. 4', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 3, 'no_40', 'No. 40', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 4, 'no_200', 'No. 200', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (171, 5, 'pan', 'Pan', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 0, 'inch_1', '1 inch', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 1, 'inch_3_4', '3/4 inch', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 2, 'no_4', 'No. 4', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 3, 'no_40', 'No. 40', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 4, 'no_200', 'No. 200', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (172, 5, 'pan', 'Pan', 2, NULL, 2, NULL, NULL);
INSERT INTO public.test_values VALUES (173, 0, 'inch_1', '1 inch', 2, NULL, 2, 2.80, 1.8);
INSERT INTO public.test_values VALUES (173, 1, 'inch_3_4', '3/4 inch', 2, NULL, 2, 2.90, 1.9);
INSERT INTO public.test_values VALUES (173, 2, 'no_4', 'No. 4', 2, NULL, 2, 3.00, 2.0);
INSERT INTO public.test_values VALUES (173, 3, 'no_40', 'No. 40', 2, NULL, 2, 3.10, 2.1);
INSERT INTO public.test_values VALUES (173, 4, 'no_200', 'No. 200', 2, NULL, 2, 3.20, 2.2);


--
-- Data for Name: tests; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (85, 'saa_Mi_1_inch', 'Individual Mass 1 inch', 'Officia dignissimos tempora commodi ', 1, false, false, false, false, 12, '', 54, true, NULL, 81, '2026-07-17 13:34:03.488872+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (86, 'saa_Mi_3_4_inch', 'Individual Mass 3/4 inch', 'Officia dignissimos tempora commodi ', 1, false, false, false, false, 12, '', 54, true, NULL, 82, '2026-07-17 13:34:55.375851+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (87, 'saa_Mi_no_4', 'Individual Mass No. 4', 'Officia dignissimos tempora commodi', 1, false, false, false, false, 12, '', 54, true, NULL, 83, '2026-07-17 13:35:39.91469+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (88, 'saa_Mi_no_40', 'Individual Mass No. 40', 'Officia dignissimos tempora commodi ', 1, false, false, false, false, 12, '', 54, true, NULL, 84, '2026-07-17 13:37:37.10508+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (89, 'saa_Mi_no_200', 'Individual Mass No. 200', 'Officia dignissimos tempora commodi', 1, false, false, false, false, 12, '', 54, true, NULL, 85, '2026-07-17 13:39:50.594124+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (90, 'saa_Mi_pan', 'Individual Mass Pan', 'Officia dignissimos tempora commodi', 1, false, false, false, false, 12, '', 54, true, NULL, 86, '2026-07-17 13:40:52.598601+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (102, 'env_temp', 'Ambient Laboratory Temperature', 'Continuous room temperature monitoring (Target: 20.0°C ± 3.0°C)', 1, true, true, false, false, 14, '', 60, true, '2026-10-14 19:01:17.213306+03', 152, '2026-01-10 10:00:00+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (103, 'env_rh', 'Ambient Relative Humidity', 'Continuous room humidity monitoring (Target: 40% - 65%)', 1, true, true, false, false, 14, '', 60, true, '2026-10-14 19:01:17.213306+03', 153, '2026-01-10 10:00:00+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (104, 'env_airvel', 'Fume Hood Air Velocity', 'Fume hood face velocity monitoring (Target: 0.40 - 0.60 m/s)', 1, true, true, false, false, 14, '', 61, true, '2026-10-10 16:46:10.484034+03', 154, '2026-01-10 10:00:00+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (105, 'cod', 'Chemical Oxygen Demand', 'Closed Reflux Titrimetric COD Analysis', 1, false, false, true, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 130, '2026-09-09 15:21:56.121192+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (107, 'fas_V_K2Cr2O7_initial', 'Initial Burette Reading', 'Initial Burette Reading', 2, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.68377+03', 96, '2026-09-12 12:46:35.60068+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (108, 'fas_V_K2Cr2O7_final', 'Final Burette Reading', 'Final Burette Reading', 2, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.68377+03', 97, '2026-09-12 12:53:07.357891+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (109, 'fas_V', 'FAS Net Titrant Volume', 'Net Titrant Volume', 2, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.683771+03', 98, '2026-09-12 12:55:19.785631+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (110, 'fas_M_K2Cr2O7', 'Molarity of Standard K2Cr2O7 Solution', 'Molarity of Primary Standard K2Cr2O7 Solution', 1, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.68362+03', 100, '2026-09-12 13:11:50.515505+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (111, 'fas_M_i', 'Molarity of Individual Titration Replicates', 'Molarity of Individual Titration Replicates', 2, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.68377+03', 101, '2026-09-12 13:36:55.351662+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (113, 'fas_s', 'FAS Standard Deviation', 'Sample Standard Deviation', 1, true, false, false, false, NULL, '', NULL, true, '2026-10-10 16:10:55.683771+03', 104, '2026-09-12 13:59:35.682935+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (114, 'fas_rsd', 'FAS Relative Standard Deviation', 'Relative Standard Deviation (Precision)', 1, false, false, false, false, NULL, '', NULL, true, '2026-10-10 16:10:55.683771+03', 105, '2026-09-12 14:02:33.487218+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (115, 'fas_nm_K2Cr2O7', 'Net Mass of Primary Standard  K2Cr2O7', 'Net Mass of Primary Standard  K2Cr2O7', 1, true, false, false, false, 13, NULL, NULL, true, '2026-10-10 16:10:55.683772+03', 99, '2026-09-12 14:33:34.844492+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (125, 'dcr_V_FAS_i', 'Net Titrant Volume', 'Net Titrant Volume of Ferrous Ammonium Sulfate (FAS) required for oxidation', 2, true, false, false, false, 13, '', 70, true, NULL, 113, '2026-09-16 17:22:41.452201+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (127, 'dcr_N_grav', 'Gravimetric Normality', 'Gravimetric Normality', 1, true, false, false, false, 13, '', 70, true, NULL, 115, '2026-09-16 17:26:09.579786+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (128, 'dcr_Bias', 'Percentage Relative Bias', 'Percentage Relative Bias', 1, false, false, false, false, 13, '', 70, true, NULL, 117, '2026-09-16 17:32:11.669093+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (129, 'dcr_s', 'Titrant Volume Standard Deviation', 'Titrant Volume Standard Deviation', 1, false, false, false, false, 13, '', 70, true, NULL, 119, '2026-09-16 17:43:30.447771+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (130, 'dcr_n', 'Aliquot Sample Count', 'Aliquot Sample Count', 1, false, false, false, false, 13, '', 70, true, NULL, 118, '2026-09-16 17:44:42.531844+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (131, 'dcr_RSD', 'Titrant Volume Relative Standard Deviation', 'Titrant Volume Relative Standard Deviation', 1, false, false, false, false, 13, '', 70, true, NULL, 120, '2026-09-16 17:49:09.934146+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (132, 'dcr_V_FAS', 'Average Titrant Volume', 'Average Titrant Volume', 1, true, false, false, false, 13, '', 70, true, NULL, 121, '2026-09-16 18:18:00.726498+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (133, 'dcr_M_titr', 'Volumetric Verification Molarity', 'Volumetric Verification Molarity', 1, true, false, false, false, 13, '', 70, true, NULL, 116, '2026-09-16 18:44:05.781227+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (135, 'dcr_M_cert', 'Digestion Solution Molarity', 'Digestion Solution Molarity', 1, false, false, true, false, 13, '', 70, true, NULL, 122, '2026-09-16 18:57:01.909521+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (136, 'dcr_N_cert', 'Digestion Solution Normality', 'Digestion Solution Normality', 1, false, false, false, false, 13, '', 70, true, NULL, 123, '2026-09-16 18:58:16.989484+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (137, 'cod_V_sample', 'Sample Volume', 'Sample Volume', 1, true, false, false, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 124, '2026-09-17 11:16:26.22189+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (138, 'cod_V_B', 'FAS Titrant Volume for Reagent Blank', 'FAS Titrant Volume for Reagent Blank', 1, true, false, false, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 125, '2026-09-17 11:23:33.366527+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (139, 'cod_V_S', 'FAS Titrant Volume for Sample', 'FAS Titrant Volume for Sample', 1, true, false, false, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 126, '2026-09-17 11:43:14.024374+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (140, 'cod_V_STD', 'FAS Titrant Volume for KHP Standard', 'FAS Titrant Volume for KHP Check Standard', 1, true, false, false, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 127, '2026-09-17 11:45:53.503766+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (155, 'std_N_thiosulfate', 'Standardized Sodium Thiosulfate Normality 0.025N', 'Standardization of Normality (N) for Sodium Thiosulfate (Na₂S₂O₃) is an essential laboratory procedure because sodium thiosulfate is a secondary standard. It absorbs water vapor, degrades over time via bacterial action, and slowly reacts with dissolved carbon dioxide, altering its true chemical concentration.
The primary methods used to accurately determine its normality rely on iodometric redox titration.', 1, false, false, true, true, 16, '', NULL, true, '2026-10-14 19:01:17.213306+03', 137, '2026-10-14 14:29:05.062503+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (164, 'pho_iso6878', 'Phosphorus (P) by EN ISO 6878', 'Reportable mass concentration of phosphorus (mg/L P) determined by ammonium molybdate spectrometry.', 1, false, false, true, false, 18, 'EN ISO 6878:2004', 71, false, NULL, 146, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (165, 'pho_dilution_factor', 'Sample Dilution Factor', 'Dilution factor applied to sample prior to spectrometric measurement (1.0 if undiluted).', 1, true, false, false, false, 18, 'EN ISO 6878:2004 Clause 8', 71, false, NULL, 147, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (93, 'saa_PPi_no_4', 'Percent Passing No. 4', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 90, '2026-07-17 14:03:55.093966+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (166, 'pho_cal_slope', 'Calibration Slope (m)', 'Slope (Abs / (mg/L P)) from linear calibration curve.', 1, true, false, false, false, 18, 'EN ISO 6878:2004 Clause 7', 71, false, NULL, 148, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (167, 'pho_cal_intercept', 'Calibration Intercept (b)', 'Y-intercept from linear calibration curve of phosphorus standards.', 1, true, false, false, false, 18, 'EN ISO 6878:2004 Clause 7', 71, false, NULL, 149, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (168, 'pho_abs_sample', 'Sample Absorbance at 880 nm', 'Measured absorbance of sample solution at 880 nm in 10 mm quartz cuvette.', 1, true, false, false, false, 18, 'EN ISO 6878:2004 Clause 6', 71, false, NULL, 150, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (169, 'pho_abs_blank', 'Reagent Blank Absorbance at 880 nm', 'Measured absorbance of reagent blank at 880 nm.', 1, true, false, false, false, 18, 'EN ISO 6878:2004 Clause 6', 71, false, NULL, 151, '2026-11-19 15:25:37.417171+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (15, 'pbd', 'Parameter BD', 'Description Parameter BD', 1, true, false, false, false, 2, NULL, 6, false, NULL, 15, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (16, 'param_ca', 'Parameter CA', 'Description Parameter CA', 1, true, false, false, false, 1, NULL, 5, false, NULL, 16, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (17, 'param_cb', 'Parameter CB', 'Description Parameter CB', 1, true, false, false, false, 1, NULL, 5, false, NULL, 17, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (18, 'param_cc', 'Parameter CC', 'Description Parameter CC', 1, true, false, false, false, 1, NULL, 5, false, NULL, 18, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (19, 'param_cd', 'Parameter CD', 'Description Parameter CD', 1, true, false, false, false, 1, NULL, 5, true, NULL, 19, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (20, 'param_da', 'Parameter DA', 'Description Parameter DA', 1, true, false, false, false, 2, NULL, 6, false, NULL, 20, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (21, 'param_db', 'Parameter DB', 'Description Parameter DB', 1, true, false, false, false, 2, NULL, 6, true, NULL, 21, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (22, 'param_dc', 'Parameter DC', 'Description Parameter DC', 1, true, false, false, false, 2, NULL, 6, true, NULL, 22, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (23, 'param_ea', 'Parameter EA', 'Description Parameter EA', 1, true, false, false, false, 3, NULL, 12, false, NULL, 23, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (24, 'param_eb', 'Parameter EB', 'Description Parameter EB', 1, true, false, false, false, 3, NULL, 12, true, NULL, 24, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (25, 'param_ec', 'Parameter EC', 'Description Parameter EC', 1, true, false, false, false, 3, NULL, 12, true, NULL, 25, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (26, 'param_fa', 'Parameter FA', 'Description Parameter FA', 1, true, false, false, false, 2, NULL, 6, false, NULL, 26, '2025-12-13 18:17:42.218999+02', true, '2025-12-13 18:17:42.218999+02', NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (27, 'param_fb', 'Parameter FB', 'Description Parameter FB', 1, true, false, false, false, 2, NULL, 6, true, NULL, 27, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (46, 'mco_d1', 'Diameter 1', 'First diameter measurement of cylindrical specimen', 1, true, false, false, false, NULL, NULL, NULL, true, '2026-10-10 12:21:48.917742+03', 44, '2026-07-04 23:47:20.474144+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (47, 'mco_d2', 'Diameter 2', 'Second diameter measurement of cylindrical specimen', 1, true, false, false, false, NULL, NULL, NULL, true, '2026-10-10 12:21:48.91785+03', 45, '2026-07-04 23:48:04.628515+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (48, 'mco_h1', 'Height 1', 'First height measurement of cylindrical specimen', 1, true, false, false, false, NULL, NULL, NULL, true, '2026-10-10 12:21:48.917851+03', 46, '2026-07-04 23:48:44.605356+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (49, 'mco_h2', 'Height 2', 'Second height measurement of cylindrical specimen', 1, true, false, false, false, NULL, NULL, NULL, true, '2026-10-10 12:21:48.917851+03', 47, '2026-07-04 23:49:24.318518+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (51, 'mco_sigma', ' Compressive Strength', 'Compressive strength is defined as the maximum force applied divided by the cross-sectional area.', 1, false, false, true, false, 6, NULL, 20, true, '2026-10-10 12:21:48.917851+03', 42, '2026-07-06 03:30:35.730139+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (52, 'mco_ldr', 'Aspect Ratio', 'Length-to-Diameter ratio.', 1, false, false, true, false, 6, NULL, 20, true, '2026-10-10 12:21:48.917851+03', 43, '2026-07-06 04:44:58.706412+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (1, 'test_a', 'Test A', 'Description Test A', 1, false, false, true, false, 1, 'ref A', 5, true, NULL, 1, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (2, 'test_b', 'Test B', 'Description Test B', 1, false, false, true, false, 2, 'ref B', 6, true, NULL, 2, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (3, 'test_c', 'Test C', 'Description Test C', 1, false, false, true, false, 1, 'ref C', 5, true, NULL, 3, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (4, 'test_d', 'Test D', 'Description Test D', 1, false, false, true, false, 2, 'ref D', 6, true, NULL, 4, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (5, 'test_e', 'Test E', 'Description Test E', 1, false, false, false, false, 3, 'ref E', 12, false, NULL, 5, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (6, 'param_aa', 'Parameter AA', 'Description Parameter AA', 1, true, false, false, false, 1, NULL, 5, true, NULL, 6, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (7, 'param_ab', 'Parameter AB', 'Description Parameter AB', 1, true, false, false, false, 1, NULL, 5, true, NULL, 7, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (9, 'param_ad', 'Parameter AD', 'Description Parameter AD', 1, true, false, false, false, 1, NULL, 5, true, NULL, 9, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (10, 'param_ae', 'Parameter AE', 'Description Parameter AE', 1, true, false, false, false, 1, NULL, 5, true, NULL, 10, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (11, 'param_af', 'Parameter AF', 'Description Parameter AF', 1, true, false, false, false, 1, NULL, 5, true, NULL, 11, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (12, 'param_ba', 'Parameter BA', 'Description Parameter BA', 1, true, false, false, false, 2, NULL, 6, true, NULL, 12, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (14, 'param_bc', 'Parameter BC', 'Description Parameter BC', 1, true, false, false, false, 2, NULL, 6, true, NULL, 14, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (50, 'mco_P', 'Maximum Load', 'Value at failure', 1, true, false, false, false, NULL, NULL, NULL, true, '2026-10-10 12:21:48.917851+03', 49, '2026-07-06 03:27:42.807334+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (28, 'test_g', 'Test G', 'Description Test G', 1, false, false, true, false, 1, NULL, 5, true, '2026-11-14 13:21:00.977178+02', 28, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (141, 'cod_M_FAS', 'Standardized FAS Molarity', 'Standardized FAS Molarity', 1, true, false, false, false, 13, '', 56, true, NULL, 128, '2026-09-17 11:47:21.228918+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (143, 'cod_recovery', 'Quality Check Recovery (KHP Standard)', 'Quality Check Recovery (KHP Standard)', 1, false, false, false, false, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 131, '2026-09-17 12:09:08.920187+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (8, 'param_ac', 'Parameter AC', 'Description Parameter AC', 1, true, false, false, false, 1, NULL, 5, true, NULL, 8, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (144, 'cert_Cd', 'Certified Cadmium Mass Concentration', 'Certified elemental concentration of Cadmium (Cd) in standard stock matrix', 1, false, false, false, true, 15, '', NULL, false, NULL, 156, '2026-10-10 11:15:24.164588+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (145, 'cert_Cu', 'Certified Copper Mass Concentration', 'Certified elemental concentration of Copper (Cu) in standard stock matrix', 1, false, false, false, true, 15, '', NULL, false, NULL, 157, '2026-10-10 11:15:24.174661+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (146, 'cert_Pb', 'Certified Lead Mass Concentration', 'Certified elemental concentration of Lead (Pb) in standard stock matrix', 1, false, false, false, true, 15, '', NULL, false, NULL, 158, '2026-10-10 11:15:24.174733+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (29, 'pga', 'Parameter GA', NULL, 1, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977178+02', 36, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (31, 'pgc', 'Parameter GC', NULL, 1, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977179+02', 38, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (41, 'test_h', 'Test H', 'Description Test H', 1, false, false, true, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.97718+02', 29, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (42, 'tlb', 'Test LB', 'Description Test LB', 1, false, false, true, false, 1, NULL, 5, true, '2026-11-14 13:21:00.97718+02', 32, '2025-12-27 21:25:52.613339+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (147, 'cert_Zn', 'Certified Zinc Mass Concentration', 'Certified elemental concentration of Zinc (Zn) in standard stock matrix', 1, false, false, false, true, 15, '', NULL, false, NULL, 159, '2026-10-10 11:15:24.174766+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (148, 'cert_Y', 'Certified Yttrium Mass Concentration', 'Certified elemental concentration of Yttrium (Y) internal standard stock matrix', 1, false, false, false, true, 15, '', NULL, false, NULL, 155, '2026-10-10 11:15:24.175009+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (149, 'std_M_FAS', 'Standardized FAS Molarity 0.1 M', 'Ferrous Ammonium Sulfate (FAS, or Mohr''s salt, Fe(NH4)2(SO4)2*6H2O, molar mass ≈ 392 g/mol) can often be prepared as a primary standard at 0.05 M (M/20) or 0.1 M, or it can be standardized against a known oxidant like potassium dichromate (K2Cr2O7) or ceric ammonium sulfate.
', 1, false, false, true, true, 13, '', 56, true, '2026-10-10 16:46:10.484034+03', 129, '2026-10-10 14:33:21.890869+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (13, 'param_bb', 'Parameter BB', 'Description Parameter BB', 1, true, false, false, false, 2, NULL, 6, true, NULL, 13, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (38, 'test_k', 'Test K', NULL, 1, false, false, true, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977179+02', 31, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (44, 'tme', 'Test ME', 'Description Test ME', 1, false, false, false, false, 3, NULL, 12, true, '2026-11-14 13:21:00.97718+02', 34, '2025-12-27 21:27:51.890718+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (150, 'cert_sol_KIO3', 'Certified Potassium Iodate Normality 0.025N', 'Certified assay or normality value for Potassium Iodate reagent lots', 1, false, false, false, true, NULL, '', NULL, true, '2026-10-14 19:01:17.213306+03', 144, '2026-10-13 12:17:06.452374+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (151, 'cert_pwd_KIO3', 'Certified Potassium Iodate Purity', 'Certified percentual purity value for Potassium Iodate reagent lots in solid form', 1, false, false, false, true, NULL, '', NULL, false, NULL, 145, '2026-10-13 13:16:50.652733+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (152, 'wdo_V_s', 'Sample Volume', 'Pellentesque malesuada nulla a mi.', 1, true, false, false, false, 16, '', NULL, true, '2026-10-14 15:34:23.587252+03', 134, '2026-10-14 11:40:54.07004+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (153, 'wdo_B_i', 'Initial Burette Reading', 'Maecenas tincidunt lacus at velit.', 1, true, false, false, false, 16, '', NULL, true, '2026-10-14 16:46:29.083301+03', 135, '2026-10-14 11:42:19.317154+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (154, 'wdo_B_f', 'Final Burette Reading', 'Pellentesque consectetuer gravida nunc.', 1, true, false, false, false, 16, '', NULL, true, '2026-10-14 16:46:29.083301+03', 136, '2026-10-14 11:43:32.068719+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (96, 'saa_loss', 'Sieve Loss', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 94, '2026-07-17 14:15:54.980197+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (30, 'pgb', 'Parameter GB', NULL, 2, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977179+02', 37, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (36, 'pgd', 'Parameter GD', NULL, 2, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977179+02', 39, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (37, 'test_j', 'Test J', NULL, 2, false, false, true, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.977179+02', 30, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (43, 'tlba', 'Test LBA', 'Description Test LBA', 2, false, false, true, false, 2, NULL, 6, true, '2026-11-14 13:21:00.97718+02', 33, '2025-12-27 21:26:41.616588+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (91, 'saa_PPi_1_inch', 'Percent Passing 1 inch', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 88, '2026-07-17 13:44:56.420411+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (92, 'saa_PPi_3_4_inch', 'Percent Passing 3/4 inch', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 89, '2026-07-17 13:52:31.975998+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (94, 'saa_PPi_no_40', 'Percent Passing No. 40', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 91, '2026-07-17 14:05:31.566425+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (40, 'pgf', 'Parameter GF', NULL, 2, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.976919+02', 41, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (95, 'saa_PPi_no_200', 'Percent Passing No. 200', 'Excepturi beatae quibusdam', 1, false, false, true, false, 12, '', 54, true, NULL, 92, '2026-07-17 14:07:32.07714+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (39, 'pge', 'Parameter GE', NULL, 2, true, false, false, false, NULL, NULL, NULL, true, '2026-11-14 13:21:00.97718+02', 40, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (45, 'tmae', 'Test MAE', 'Description Test MAE', 2, false, false, true, false, 2, NULL, 6, true, '2026-11-14 13:21:00.97718+02', 35, '2025-12-27 21:29:25.300316+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (53, 'tss_V', 'Aliquot Volume', 'Occaecati iusto explicabo excepturi beatae quibusdam', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 12:39:00.931617+03', 54, '2026-07-07 17:40:56.8302+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (54, 'tss_W', 'Dry Residue Weight', 'Consequuntur iusto optio impedit iusto nihil quia', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 12:39:00.931617+03', 55, '2026-07-07 17:42:18.803509+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (55, 'tss_X', 'Total Suspended Solids', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, false, false, true, false, 7, '', 31, true, '2026-10-10 12:39:00.931617+03', 50, '2026-07-07 17:54:28.497264+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (56, 'tss_RSD', 'Relative Standard Deviation', 'Officia dignissimos tempora commodi ', 1, false, false, true, false, 7, '', 31, true, '2026-10-10 12:39:00.931617+03', 51, '2026-07-07 17:56:01.722304+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (57, 'tss_n', 'Sample Size', 'Sunt saepe veniam recusandae ex fuga id', 1, false, false, true, false, NULL, '', NULL, true, '2026-10-10 12:39:00.931617+03', 52, '2026-07-07 17:58:54.090721+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (58, 'tss_Xi', 'Normalized Value', 'Excepturi beatae quibusdam', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 12:39:00.931617+03', 53, '2026-07-07 18:10:17.482345+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (59, 'lod_m0', 'Tare Weight', 'Occaecati iusto explicabo excepturi beatae quibusdam', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 13:49:45.209391+03', 60, '2026-07-09 15:25:02.623865+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (60, 'lod_m1', 'Wet + Bottle', 'Consequuntur iusto optio impedit iusto nihil quia', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 13:49:45.209529+03', 61, '2026-07-09 15:26:46.785417+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (61, 'lod_m2', 'Dry + Bottle', 'Officia dignissimos tempora commodi ', 2, true, false, false, false, NULL, '', NULL, true, '2026-10-10 13:49:45.20953+03', 62, '2026-07-09 15:28:42.886268+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (62, 'lod_i', 'Sample Moisture', 'Excepturi beatae quibusdam', 2, false, false, true, false, 8, '', 34, true, '2026-10-10 13:49:45.20953+03', 57, '2026-07-09 15:41:38.255198+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (63, 'lod_X', 'Mean Moisture', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, false, false, true, false, 8, '', 34, true, '2026-10-10 13:49:45.20953+03', 56, '2026-07-09 15:45:58.044612+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (64, 'lod_s', 'Standard Deviation', 'Officia dignissimos tempora commodi ', 1, false, false, true, false, NULL, '', NULL, true, '2026-10-10 13:49:45.20953+03', 58, '2026-07-09 15:53:53.339483+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (65, 'lod_n', 'Sample Count', 'Sunt saepe veniam recusandae ex fuga id', 1, false, false, true, false, NULL, '', NULL, true, '2026-10-10 13:49:45.20953+03', 59, '2026-07-09 15:57:47.072723+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (66, 'pca_H', 'Core Height', 'Consequuntur iusto optio impedit iusto nihil quia', 2, false, false, true, false, 9, '', 41, true, NULL, 64, '2026-07-11 19:01:44.239687+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (67, 'pca_A', 'Dry Mass', 'Occaecati iusto explicabo excepturi beatae quibusdam', 2, true, false, false, false, 10, '', 43, true, NULL, 70, '2026-07-11 19:03:06.2863+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (68, 'pca_B', 'Saturated Surface-Dry Mass', 'Officia dignissimos tempora commodi', 2, true, false, false, false, 10, '', 43, true, NULL, 71, '2026-07-11 19:05:13.668253+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (69, 'pca_C', 'Submerged Mass', 'Excepturi beatae quibusdam', 2, true, false, false, false, 10, '', 43, true, NULL, 72, '2026-07-11 19:09:24.462621+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (72, 'pca_MH', 'Average Pavement Thickness', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, false, false, true, false, 9, '', 41, true, NULL, 63, '2026-07-11 19:48:30.052621+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (73, 'pca_G_mb', 'Core Specific Gravity', 'Excepturi beatae quibusdam', 2, false, false, true, false, 10, '', 43, true, NULL, 65, '2026-07-11 20:39:28.774076+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (74, 'pca_s_c', 'Compaction Standard Deviation', 'Excepturi beatae quibusdam', 1, false, false, true, false, NULL, '', NULL, true, NULL, 68, '2026-07-11 21:11:04.522057+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (75, 'pca_n', 'Core Sample Count', 'Sunt saepe veniam recusandae ex fuga id', 1, false, false, true, false, NULL, '', NULL, true, NULL, 69, '2026-07-11 21:13:53.951992+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (76, 'pca_MC', 'Average Compaction', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, false, false, true, false, 10, '', 43, true, NULL, 67, '2026-07-11 21:51:30.902295+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (77, 'pca_C_i', 'In-Place Compaction', 'Occaecati iusto explicabo excepturi beatae quibusdam', 2, true, false, false, false, 10, '', 43, true, NULL, 66, '2026-07-11 21:54:52.724803+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (78, 'saa_M_initial', 'Initial Dry Sample Weight', 'Consequuntur iusto optio impedit iusto nihil quia', 1, false, false, true, false, 12, '', 54, true, NULL, 73, '2026-07-17 12:57:37.57851+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (79, 'saa_cw_1_inch', 'Cumulative Weight 1 inch', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 74, '2026-07-17 13:22:09.84019+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (80, 'saa_cw_3_4_inch', 'Cumulative Weight 3/4 inch', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 75, '2026-07-17 13:23:10.505012+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (81, 'saa_cw_no_4', 'Cumulative Weight No. 4', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 76, '2026-07-17 13:24:47.212141+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (82, 'saa_cw_no_40', 'Cumulative Weight No. 40', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 77, '2026-07-17 13:26:36.087361+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (83, 'saa_cw_no_200', 'Cumulative Weight No. 200', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 78, '2026-07-17 13:27:37.566801+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (84, 'saa_cw_pan', 'Cumulative Weight Pan', 'Occaecati iusto explicabo excepturi beatae quibusdam', 1, true, false, false, false, 12, '', 54, true, NULL, 79, '2026-07-17 13:30:46.876739+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (112, 'fas_M', 'FAS Molarity', 'Mean FAS Molarity', 1, false, false, true, false, 13, '', NULL, true, NULL, 102, '2026-09-12 13:54:12.166195+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (170, 'mco_sz', 'Size', 'Specimen size measurements', 3, true, false, false, false, NULL, '', NULL, true, '2026-12-18 17:52:12.907647+02', 48, '2026-12-18 16:51:34.054385+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (116, 'fas_V_K2Cr2O7', 'Primary Standard Volum', 'Volume of K2Cr2O7 solution in water (Type I Ultrapure Water)', 2, true, false, false, false, 13, '', 57, true, '2026-10-10 16:10:55.683772+03', 95, '2026-09-12 16:29:22.415053+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (117, 'fas_n', 'FAS Replicate Count', 'Replicate Count', 1, false, false, false, false, NULL, '', NULL, true, '2026-10-10 16:10:55.683772+03', 103, '2026-09-14 19:25:56.04938+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (118, 'dcr_m1', 'Mass of Empty Glass Weighing Boat', 'Mass of Empty Glass Weighing Boat', 1, true, false, false, false, 13, '', 70, true, NULL, 106, '2026-09-16 17:05:17.836387+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (119, 'dcr_m2', 'Mass of Boat + Pre-Dried K2Cr2O7', 'Mass of Boat + Pre-Dried K2Cr2O7', 1, true, false, false, false, 13, '', 70, true, NULL, 107, '2026-09-16 17:06:30.524424+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (120, 'dcr_V_flask', 'Flask Nominal Volume', 'Target Volumetric Flask Nominal Volume', 1, true, false, false, false, 13, '', 70, true, NULL, 108, '2026-09-16 17:08:13.802054+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (121, 'dcr_M_FAS', 'Ferrous Ammonium Sulfate Molarity', 'Standardized Ferrous Ammonium Sulfate Molarity', 1, true, false, false, false, 13, '', 70, true, NULL, 109, '2026-09-16 17:12:59.383846+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (122, 'dcr_V_dig', 'Aliquot Volume Digestion Solution', 'Aliquot Volume Digestion Solution', 1, true, false, false, false, 13, '', 70, true, NULL, 110, '2026-09-16 17:19:13.856815+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (123, 'dcr_V_init', 'Initial Buret Volume', 'Initial Buret Volume', 2, true, false, false, false, 13, '', 70, true, NULL, 111, '2026-09-16 17:20:13.352771+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (124, 'dcr_V_final', 'Final Buret Volume', 'Final Buret Volume', 2, true, false, false, false, 13, '', 70, true, NULL, 112, '2026-09-16 17:20:49.751802+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (126, 'dcr_M_grav', 'Gravimetric Molarity', 'Gravimetric Molarity', 1, true, false, false, false, 13, '', 70, true, NULL, 114, '2026-09-16 17:24:00.73559+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (156, 'wdo_V_b', 'Reagent Blank Correction Volume', 'Reagent Blank Correction Volume', 1, false, false, true, true, 16, '', NULL, true, '2026-10-14 16:46:29.0833+03', 133, '2026-10-14 15:22:30.426247+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (157, 'wdo_DO', 'Dissolved Oxygen Concentration', 'Dissolved Oxygen Concentration', 1, false, false, true, false, 16, '', NULL, true, '2026-10-14 15:34:23.587251+03', 132, '2026-10-14 15:25:31.682792+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (158, 'ths_V_std', 'Primary Standard Aliquot Volume', 'Primary Standard Aliquot Volume', 1, true, false, false, false, 17, '', NULL, true, '2026-10-14 19:01:17.213306+03', 138, '2026-10-14 16:58:24.474207+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (159, 'ths_V_i', 'Initial Burette Reading', 'Initial Burette Reading', 2, true, false, false, false, 17, '', NULL, true, '2026-10-14 19:01:17.213306+03', 139, '2026-10-14 17:08:01.187751+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (160, 'ths_V_f', 'Final Burette Reading', 'Final Burette Reading', 2, true, false, false, false, 17, '', NULL, true, '2026-10-14 19:01:17.213306+03', 140, '2026-10-14 17:09:03.21796+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (161, 'ths_RSD', 'Relative Standard Deviation', 'Relative Standard Deviation', 1, false, false, false, false, 17, '', NULL, true, '2026-10-14 19:01:17.213306+03', 142, '2026-10-14 17:12:19.610362+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (162, 'ths_n', 'Sample Count', 'Sample Count', 1, false, false, false, false, NULL, '', NULL, true, '2026-10-14 19:01:17.213306+03', 143, '2026-10-14 17:14:28.634667+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (163, 'ths_V_t', 'Titrant Volume Consumed', 'Titrant Volume Consumed', 2, true, false, false, false, 17, '', NULL, true, '2026-10-14 19:01:17.213306+03', 141, '2026-10-14 17:16:38.906804+03', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (171, 'saa_cw', 'Cumulative Weight', 'Proin fermentum leo vel orci.', 3, true, false, false, false, 12, '', 54, true, '2026-12-18 21:57:39.506929+02', 80, '2026-12-18 18:20:00.237405+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (172, 'saa_Mi', 'Individual Mass', 'Duis sapien sem, aliquet nec, commodo eget, consequat quis, neque.', 3, false, false, false, false, 12, NULL, 54, true, '2026-12-18 21:57:39.507005+02', 87, '2026-12-18 18:27:25.161335+02', false, NULL, NULL);
INSERT INTO public.tests OVERRIDING SYSTEM VALUE VALUES (173, 'saa_PPi', 'Percent Passing', 'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.', 3, false, false, true, false, 12, NULL, 54, true, '2026-12-18 21:57:39.507005+02', 93, '2026-12-18 18:34:04.749117+02', false, NULL, NULL);


--
-- Data for Name: units; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (5, 'pcs', 'Count', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (6, 'box', 'Count', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (7, 'pack', 'Count', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (8, 'Unit', 'Count', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (9, '%', 'Percentage', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (10, 'n.a.', 'Not Applicable', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (3, 'L', 'Liters (Volume)', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (16, '°C', 'Degrees Celsius (Temperature)', '2026-01-10 10:00:00+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (17, '% RH', 'Percentage Relative Humidity', '2026-01-10 10:00:00+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (19, 'mg/L O2', 'Milligrams Oxygen per Liter', '2026-01-10 10:00:00+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (20, 'mol/L', 'Molar concentration', '2026-09-12 13:12:21.4765+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (18, 'm/s', 'Meters per second (Velocity)', '2026-01-10 10:00:00+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (14, 'mg', 'Milligrams (Mass)', '2026-07-07 17:33:10.295159+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (15, 'mg/L', 'Milligram per Liter (Concentration)', '2026-07-07 17:45:38.624869+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (11, 'mm', 'Millimeters (Length)', '2026-07-04 23:31:32.732861+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (4, 'mL', 'Milliliters (Volume)', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (13, 'MPa', 'Megapascals (Force)', '2026-07-04 23:36:03.197749+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (12, 'kN', 'Kilo Newtons (Force)', '2026-07-04 23:33:34.00052+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (1, 'kg', 'Kilo Grams (Weight)', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (2, 'g', 'Grams (Weight)', '2025-12-13 18:17:42.218999+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (22, 'eq/L (N)', 'Normal (Concentration)', '2026-09-15 19:27:20.683085+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (21, 'mol/L (M)', 'Molar Concentration', '2026-09-12 13:37:25.553825+03');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (24, 'AU', 'Absorbance units at 880 nm', '2026-11-19 15:25:37.417171+02');
INSERT INTO public.units OVERRIDING SYSTEM VALUE VALUES (23, 'mg/L per AU', 'Inverse slope sensitivity factor (mg/L per AU)', '2026-11-19 15:25:37.417171+02');


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (2, 'bob', 'BO', 'bob@qc.lab', 'Bob', 'Johnson', false, false, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (3, 'charlie', 'CH', 'charlie@qc.lab', 'Charlie', 'Brown', false, false, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (4, 'david', 'DV', 'david@qc.lab', 'David', 'Miller', false, false, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', true, '2026-01-23 22:42:12.337979+02', 'Some explanations ...');
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (5, 'eve', 'EV', 'eve@qc.lab', 'Eve', 'Adams', false, true, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (6, 'frank', 'FR', 'frank@qc.lab', 'Frank', 'Wright', false, true, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (7, 'grace', 'GR', 'grace@qc.lab', 'Grace', 'Davis', false, false, true, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, NULL, NULL, NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (8, 'heidi', 'HE', 'heidi@qc.lab', 'Heidi', 'Turner', true, false, false, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, '646582b1-660d-4823-9c1e-3528d41a2d1b', '2025-12-13 18:17:42.218999+02', NULL, NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (10, 'TECH12', 'T12', 'm.vance@lab.local', 'M.', 'Vance', false, true, false, NULL, NULL, false, NULL, 0, false, NULL, NULL, NULL, NULL, NULL, '2026-10-13 12:21:45.756857+03', false, NULL, NULL);
INSERT INTO public.users OVERRIDING SYSTEM VALUE VALUES (1, 'alice', 'AL', 'alice@qc.lab', 'Alice', 'Smith', true, true, true, '$2b$12$2r5/qy12nsTXwZCtEAO/8.G1GimD5JzdgCjMqvtUlRGYHQldOcaNC', '204b3731437142bd9e914c3accc943be', false, '2025-12-13 18:17:42.218999+02', 0, false, NULL, '7d828647-9841-4d54-9b9d-cb6b5baa52e1', '2026-12-18 23:20:42.399587+02', '2026-12-19 11:20:42.39974+02', NULL, '2025-12-13 18:17:42.218999+02', false, NULL, NULL);


--
-- Data for Name: value_types; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.value_types OVERRIDING SYSTEM VALUE VALUES (1, 'integer');
INSERT INTO public.value_types OVERRIDING SYSTEM VALUE VALUES (2, 'real');
INSERT INTO public.value_types OVERRIDING SYSTEM VALUE VALUES (3, 'boolean');
INSERT INTO public.value_types OVERRIDING SYSTEM VALUE VALUES (4, 'enum');


--
-- Name: audit_logs_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.audit_logs_id_seq', 46, true);


--
-- Name: categories_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.categories_id_seq', 7, true);


--
-- Name: certification_headers_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.certification_headers_id_seq', 23, true);


--
-- Name: electronic_signatures_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.electronic_signatures_id_seq', 38, true);


--
-- Name: equipment_calibrations_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.equipment_calibrations_id_seq', 195, true);


--
-- Name: equipment_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.equipment_id_seq', 42, true);


--
-- Name: form_condition_evals_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.form_condition_evals_id_seq', 487, true);


--
-- Name: form_evals_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.form_evals_id_seq', 33, true);


--
-- Name: form_groups_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.form_groups_id_seq', 18, true);


--
-- Name: forms_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.forms_id_seq', 27, true);


--
-- Name: materials_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.materials_id_seq', 82, true);


--
-- Name: measurement_details_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.measurement_details_id_seq', 69, true);


--
-- Name: norms_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.norms_id_seq', 18, true);


--
-- Name: reagent_suppliers_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.reagent_suppliers_id_seq', 7, true);


--
-- Name: receptions_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.receptions_id_seq', 453, true);


--
-- Name: receptions_id_seq1; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.receptions_id_seq1', 37, true);


--
-- Name: reports_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.reports_id_seq', 43, true);


--
-- Name: sop_versions_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.sop_versions_id_seq', 140, true);


--
-- Name: sops_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.sops_id_seq', 71, true);


--
-- Name: spec_headers_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.spec_headers_id_seq', 33, true);


--
-- Name: spec_test_evals_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.spec_test_evals_id_seq', 442, true);


--
-- Name: tests_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.tests_id_seq', 173, true);


--
-- Name: units_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.units_id_seq', 24, true);


--
-- Name: users_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.users_id_seq', 10, true);


--
-- Name: value_types_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.value_types_id_seq', 5, false);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id);


--
-- Name: categories categories_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_code_key UNIQUE (code);


--
-- Name: categories categories_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_name_key UNIQUE (name);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: category_tests category_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.category_tests
    ADD CONSTRAINT category_tests_pkey PRIMARY KEY (category_id, test_id);


--
-- Name: certificate_tests certificate_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_pkey PRIMARY KEY (certificate_id, report_id, test_id, idx, measurement_id);


--
-- Name: certificates certificates_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_pkey PRIMARY KEY (id);


--
-- Name: control_codes control_codes_material_id_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.control_codes
    ADD CONSTRAINT control_codes_material_id_code_key UNIQUE (material_id, code);


--
-- Name: control_codes control_codes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.control_codes
    ADD CONSTRAINT control_codes_pkey PRIMARY KEY (id);


--
-- Name: electronic_signatures electronic_signatures_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.electronic_signatures
    ADD CONSTRAINT electronic_signatures_pkey PRIMARY KEY (id);


--
-- Name: equipment_calibration_statuses equipment_calibration_statuses_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_calibration_statuses
    ADD CONSTRAINT equipment_calibration_statuses_name_key UNIQUE (name);


--
-- Name: equipment_calibration_statuses equipment_calibration_statuses_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_calibration_statuses
    ADD CONSTRAINT equipment_calibration_statuses_pkey PRIMARY KEY (id);


--
-- Name: equipment_calibrations equipment_calibrations_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_calibrations
    ADD CONSTRAINT equipment_calibrations_pkey PRIMARY KEY (id);


--
-- Name: equipments equipment_equipment_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipments
    ADD CONSTRAINT equipment_equipment_code_key UNIQUE (equipment_code);


--
-- Name: equipments equipment_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipments
    ADD CONSTRAINT equipment_pkey PRIMARY KEY (id);


--
-- Name: equipment_statuses equipment_statuses_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_statuses
    ADD CONSTRAINT equipment_statuses_name_key UNIQUE (name);


--
-- Name: equipment_statuses equipment_statuses_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_statuses
    ADD CONSTRAINT equipment_statuses_pkey PRIMARY KEY (id);


--
-- Name: equipments equipments_serial_number_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipments
    ADD CONSTRAINT equipments_serial_number_key UNIQUE (serial_number);


--
-- Name: form_condition_evals form_condition_evals_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_condition_evals
    ADD CONSTRAINT form_condition_evals_pkey PRIMARY KEY (id);


--
-- Name: form_eval_params form_eval_params_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_eval_params
    ADD CONSTRAINT form_eval_params_pkey PRIMARY KEY (eval_id, form_id, test_id, idx);


--
-- Name: form_evals form_evals_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_evals
    ADD CONSTRAINT form_evals_pkey PRIMARY KEY (id);


--
-- Name: form_groups form_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_groups
    ADD CONSTRAINT form_groups_pkey PRIMARY KEY (id);


--
-- Name: form_param_values form_param_values_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_param_values
    ADD CONSTRAINT form_param_values_pkey PRIMARY KEY (form_id, test_id, key_idx);


--
-- Name: form_params form_params_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_params
    ADD CONSTRAINT form_params_pkey PRIMARY KEY (form_id, test_id);


--
-- Name: forms forms_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.forms
    ADD CONSTRAINT forms_pkey PRIMARY KEY (id);


--
-- Name: material_tests material_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_tests
    ADD CONSTRAINT material_tests_pkey PRIMARY KEY (material_id, test_id);


--
-- Name: materials materials_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.materials
    ADD CONSTRAINT materials_code_key UNIQUE (code);


--
-- Name: materials materials_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.materials
    ADD CONSTRAINT materials_name_key UNIQUE (name);


--
-- Name: materials materials_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.materials
    ADD CONSTRAINT materials_pkey PRIMARY KEY (id);


--
-- Name: measurement_equipments measurement_equipments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_equipments
    ADD CONSTRAINT measurement_equipments_pkey PRIMARY KEY (measurement_id, equipment_id);


--
-- Name: measurement_params measurement_params_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_pkey PRIMARY KEY (measurement_id, form_id, test_id, idx);


--
-- Name: measurement_reagent_lots measurement_reagent_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_reagent_lots
    ADD CONSTRAINT measurement_reagent_lots_pkey PRIMARY KEY (measurement_id, control_code_id);


--
-- Name: measurement_sop_versions measurement_sop_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_sop_versions
    ADD CONSTRAINT measurement_sop_versions_pkey PRIMARY KEY (measurement_id, sop_version_id);


--
-- Name: measurement_tests measurement_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_tests
    ADD CONSTRAINT measurement_tests_pkey PRIMARY KEY (measurement_id, test_id, idx);


--
-- Name: measurements measurements_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_pkey PRIMARY KEY (id);


--
-- Name: norms norms_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.norms
    ADD CONSTRAINT norms_name_key UNIQUE (name);


--
-- Name: norms norms_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.norms
    ADD CONSTRAINT norms_pkey PRIMARY KEY (id);


--
-- Name: reagent_lot_statuses reagent_lot_statuses_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lot_statuses
    ADD CONSTRAINT reagent_lot_statuses_name_key UNIQUE (name);


--
-- Name: reagent_lot_statuses reagent_lot_statuses_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lot_statuses
    ADD CONSTRAINT reagent_lot_statuses_pkey PRIMARY KEY (id);


--
-- Name: reagent_lots reagent_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lots
    ADD CONSTRAINT reagent_lots_pkey PRIMARY KEY (control_code_id);


--
-- Name: reagent_production_lots reagent_production_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_production_lots
    ADD CONSTRAINT reagent_production_lots_pkey PRIMARY KEY (control_code_id, ingredient_control_code_id);


--
-- Name: reagent_supplier_lot_cert_tests reagent_supplier_lot_cert_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lot_cert_tests
    ADD CONSTRAINT reagent_supplier_lot_cert_tests_pkey PRIMARY KEY (control_code_id);


--
-- Name: reagent_supplier_lots reagent_supplier_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lots
    ADD CONSTRAINT reagent_supplier_lots_pkey PRIMARY KEY (control_code_id);


--
-- Name: reagent_suppliers reagent_suppliers_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_suppliers
    ADD CONSTRAINT reagent_suppliers_name_key UNIQUE (name);


--
-- Name: reagent_suppliers reagent_suppliers_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_suppliers
    ADD CONSTRAINT reagent_suppliers_pkey PRIMARY KEY (id);


--
-- Name: reception_tests reception_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reception_tests
    ADD CONSTRAINT reception_tests_pkey PRIMARY KEY (reception_id, test_id);


--
-- Name: reception_types reception_types_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reception_types
    ADD CONSTRAINT reception_types_pkey PRIMARY KEY (id);


--
-- Name: receptions receptions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_pkey PRIMARY KEY (id);


--
-- Name: report_tests report_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.report_tests
    ADD CONSTRAINT report_tests_pkey PRIMARY KEY (report_id, measurement_id, test_id, idx);


--
-- Name: reports reports_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_pkey PRIMARY KEY (id);


--
-- Name: sop_versions sop_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sop_versions
    ADD CONSTRAINT sop_versions_pkey PRIMARY KEY (id);


--
-- Name: sops sops_doc_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sops
    ADD CONSTRAINT sops_doc_code_key UNIQUE (doc_code);


--
-- Name: sops sops_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sops
    ADD CONSTRAINT sops_pkey PRIMARY KEY (id);


--
-- Name: spec_test_evals spec_test_evals_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_test_evals
    ADD CONSTRAINT spec_test_evals_pkey PRIMARY KEY (id);


--
-- Name: spec_tests spec_tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_tests
    ADD CONSTRAINT spec_tests_pkey PRIMARY KEY (spec_id, test_id, key_idx);


--
-- Name: specs specs_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.specs
    ADD CONSTRAINT specs_pkey PRIMARY KEY (id);


--
-- Name: test_equipments test_equipments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_equipments
    ADD CONSTRAINT test_equipments_pkey PRIMARY KEY (test_id, equipment_id);


--
-- Name: test_reagents test_reagents_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_reagents
    ADD CONSTRAINT test_reagents_pkey PRIMARY KEY (test_id, material_id);


--
-- Name: test_structure_types test_structure_types_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_structure_types
    ADD CONSTRAINT test_structure_types_pkey PRIMARY KEY (id);


--
-- Name: test_values test_values_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_values
    ADD CONSTRAINT test_values_pkey PRIMARY KEY (test_id, key_idx);


--
-- Name: test_values test_values_test_id_key_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_values
    ADD CONSTRAINT test_values_test_id_key_key UNIQUE (test_id, key);


--
-- Name: tests tests_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tests
    ADD CONSTRAINT tests_code_key UNIQUE (code);


--
-- Name: tests tests_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tests
    ADD CONSTRAINT tests_pkey PRIMARY KEY (id);


--
-- Name: units units_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.units
    ADD CONSTRAINT units_name_key UNIQUE (name);


--
-- Name: units units_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.units
    ADD CONSTRAINT units_pkey PRIMARY KEY (id);


--
-- Name: sop_versions unq_sop_version_number; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sop_versions
    ADD CONSTRAINT unq_sop_version_number UNIQUE (sop_id, version_number);


--
-- Name: users users_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_code_key UNIQUE (code);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: users users_session_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_session_id_key UNIQUE (session_id);


--
-- Name: users users_tag_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_tag_key UNIQUE (tag);


--
-- Name: value_types value_types_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.value_types
    ADD CONSTRAINT value_types_pkey PRIMARY KEY (id);


--
-- Name: unq_single_active_sop_version; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX unq_single_active_sop_version ON public.sop_versions USING btree (sop_id) WHERE (is_active = true);


--
-- Name: certificate_tests audit_certificate_tests_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_certificate_tests_trigger AFTER INSERT OR DELETE OR UPDATE ON public.certificate_tests FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: certificates audit_certificates_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_certificates_trigger AFTER INSERT OR DELETE OR UPDATE ON public.certificates FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: form_param_values audit_form_param_values_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_form_param_values_trigger AFTER INSERT OR DELETE OR UPDATE ON public.form_param_values FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: form_params audit_form_params_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_form_params_trigger AFTER INSERT OR DELETE OR UPDATE ON public.form_params FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: forms audit_forms_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_forms_trigger AFTER INSERT OR DELETE OR UPDATE ON public.forms FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: measurement_params audit_measurement_params_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_measurement_params_trigger AFTER INSERT OR DELETE OR UPDATE ON public.measurement_params FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: measurement_tests audit_measurement_tests_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_measurement_tests_trigger AFTER INSERT OR DELETE OR UPDATE ON public.measurement_tests FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: measurements audit_measurements_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_measurements_trigger AFTER INSERT OR DELETE OR UPDATE ON public.measurements FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: report_tests audit_report_tests_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_report_tests_trigger AFTER INSERT OR DELETE OR UPDATE ON public.report_tests FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: reports audit_reports_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_reports_trigger AFTER INSERT OR DELETE OR UPDATE ON public.reports FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: spec_tests audit_spec_tests_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_spec_tests_trigger AFTER INSERT OR DELETE OR UPDATE ON public.spec_tests FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: specs audit_specs_trigger; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER audit_specs_trigger AFTER INSERT OR DELETE OR UPDATE ON public.specs FOR EACH ROW EXECUTE FUNCTION public.process_audit_log();


--
-- Name: audit_logs audit_logs_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: category_tests category_tests_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.category_tests
    ADD CONSTRAINT category_tests_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE CASCADE;


--
-- Name: category_tests category_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.category_tests
    ADD CONSTRAINT category_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: certificate_tests certificate_tests_certificates_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_certificates_id_fkey FOREIGN KEY (certificate_id) REFERENCES public.certificates(id) ON DELETE CASCADE;


--
-- Name: certificate_tests certificate_tests_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id);


--
-- Name: certificate_tests certificate_tests_report_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_report_id_fkey FOREIGN KEY (report_id) REFERENCES public.reports(id);


--
-- Name: certificate_tests certificate_tests_report_id_measurement_id_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_report_id_measurement_id_test_id_idx_fkey FOREIGN KEY (report_id, measurement_id, test_id, idx) REFERENCES public.report_tests(report_id, measurement_id, test_id, idx);


--
-- Name: certificate_tests certificate_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificate_tests
    ADD CONSTRAINT certificate_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: certificates certificates_certificate_replaced_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_certificate_replaced_id_fkey FOREIGN KEY (certificate_replaced_id) REFERENCES public.certificates(id);


--
-- Name: certificates certificates_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.control_codes(id);


--
-- Name: certificates certificates_specs_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_specs_id_fkey FOREIGN KEY (spec_id) REFERENCES public.specs(id);


--
-- Name: certificates certificates_user_cancelled_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_user_cancelled_id_fkey FOREIGN KEY (user_cancelled_id) REFERENCES public.users(id);


--
-- Name: certificates certificates_user_submitted_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.certificates
    ADD CONSTRAINT certificates_user_submitted_id_fkey FOREIGN KEY (user_submitted_id) REFERENCES public.users(id);


--
-- Name: control_codes control_codes_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.control_codes
    ADD CONSTRAINT control_codes_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(id);


--
-- Name: electronic_signatures electronic_signatures_signer_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.electronic_signatures
    ADD CONSTRAINT electronic_signatures_signer_user_id_fkey FOREIGN KEY (signer_user_id) REFERENCES public.users(id);


--
-- Name: equipment_calibrations equipment_calibrations_equipment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_calibrations
    ADD CONSTRAINT equipment_calibrations_equipment_id_fkey FOREIGN KEY (equipment_id) REFERENCES public.equipments(id) ON DELETE CASCADE;


--
-- Name: equipment_calibrations equipment_calibrations_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipment_calibrations
    ADD CONSTRAINT equipment_calibrations_status_id_fkey FOREIGN KEY (status_id) REFERENCES public.equipment_calibration_statuses(id);


--
-- Name: equipments equipments_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.equipments
    ADD CONSTRAINT equipments_status_id_fkey FOREIGN KEY (status_id) REFERENCES public.equipment_statuses(id);


--
-- Name: form_condition_evals form_condition_evals_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_condition_evals
    ADD CONSTRAINT form_condition_evals_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id) ON DELETE CASCADE;


--
-- Name: form_condition_evals form_condition_evals_form_id_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_condition_evals
    ADD CONSTRAINT form_condition_evals_form_id_test_id_idx_fkey FOREIGN KEY (form_id, test_id, key_idx) REFERENCES public.form_param_values(form_id, test_id, key_idx) ON DELETE CASCADE;


--
-- Name: form_condition_evals form_condition_evals_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_condition_evals
    ADD CONSTRAINT form_condition_evals_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: form_condition_evals form_condition_evals_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_condition_evals
    ADD CONSTRAINT form_condition_evals_test_id_idx_fkey FOREIGN KEY (test_id, key_idx) REFERENCES public.test_values(test_id, key_idx);


--
-- Name: form_eval_params form_eval_params_eval_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_eval_params
    ADD CONSTRAINT form_eval_params_eval_id_fkey FOREIGN KEY (eval_id) REFERENCES public.form_evals(id) ON DELETE CASCADE;


--
-- Name: form_eval_params form_eval_params_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_eval_params
    ADD CONSTRAINT form_eval_params_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id) ON DELETE CASCADE;


--
-- Name: form_eval_params form_eval_params_form_id_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_eval_params
    ADD CONSTRAINT form_eval_params_form_id_test_id_fkey FOREIGN KEY (form_id, test_id) REFERENCES public.form_params(form_id, test_id) ON DELETE CASCADE;


--
-- Name: form_eval_params form_eval_params_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_eval_params
    ADD CONSTRAINT form_eval_params_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: form_evals form_evals_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_evals
    ADD CONSTRAINT form_evals_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id) ON DELETE CASCADE;


--
-- Name: form_param_values form_param_values_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_param_values
    ADD CONSTRAINT form_param_values_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id) ON DELETE CASCADE;


--
-- Name: form_param_values form_param_values_form_id_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_param_values
    ADD CONSTRAINT form_param_values_form_id_test_id_fkey FOREIGN KEY (form_id, test_id) REFERENCES public.form_params(form_id, test_id) ON DELETE CASCADE;


--
-- Name: form_param_values form_param_values_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_param_values
    ADD CONSTRAINT form_param_values_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: form_param_values form_param_values_test_id_key_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_param_values
    ADD CONSTRAINT form_param_values_test_id_key_idx_fkey FOREIGN KEY (test_id, key_idx) REFERENCES public.test_values(test_id, key_idx);


--
-- Name: form_params form_params_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_params
    ADD CONSTRAINT form_params_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id) ON DELETE CASCADE;


--
-- Name: form_params form_params_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_params
    ADD CONSTRAINT form_params_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: forms forms_form_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.forms
    ADD CONSTRAINT forms_form_group_id_fkey FOREIGN KEY (form_group_id) REFERENCES public.form_groups(id);


--
-- Name: forms forms_user_canceled_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.forms
    ADD CONSTRAINT forms_user_canceled_id_fkey FOREIGN KEY (user_cancelled_id) REFERENCES public.users(id);


--
-- Name: forms forms_user_submitted_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.forms
    ADD CONSTRAINT forms_user_submitted_id_fkey FOREIGN KEY (user_submitted_id) REFERENCES public.users(id);


--
-- Name: forms forms_user_validated_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.forms
    ADD CONSTRAINT forms_user_validated_id_fkey FOREIGN KEY (user_validated_id) REFERENCES public.users(id);


--
-- Name: material_tests material_tests_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_tests
    ADD CONSTRAINT material_tests_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(id) ON DELETE CASCADE;


--
-- Name: material_tests material_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.material_tests
    ADD CONSTRAINT material_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: materials materials_norm_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.materials
    ADD CONSTRAINT materials_norm_id_fkey FOREIGN KEY (norm_id) REFERENCES public.norms(id);


--
-- Name: measurement_equipments measurement_equipments_equipment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_equipments
    ADD CONSTRAINT measurement_equipments_equipment_id_fkey FOREIGN KEY (equipment_id) REFERENCES public.equipments(id);


--
-- Name: measurement_equipments measurement_equipments_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_equipments
    ADD CONSTRAINT measurement_equipments_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id) ON DELETE CASCADE;


--
-- Name: measurement_params measurement_params_certified_reference_certificate_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_certified_reference_certificate_id_fkey FOREIGN KEY (certified_reference_certificate_id) REFERENCES public.certificates(id) NOT VALID;


--
-- Name: measurement_params measurement_params_certified_reference_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_certified_reference_control_code_id_fkey FOREIGN KEY (certified_reference_control_code_id) REFERENCES public.reagent_supplier_lots(control_code_id) NOT VALID;


--
-- Name: measurement_params measurement_params_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id);


--
-- Name: measurement_params measurement_params_form_id_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_form_id_test_id_fkey FOREIGN KEY (form_id, test_id) REFERENCES public.form_params(form_id, test_id);


--
-- Name: measurement_params measurement_params_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id) ON DELETE CASCADE;


--
-- Name: measurement_params measurement_params_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: measurement_params measurement_params_user_created_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_user_created_id_fkey FOREIGN KEY (user_created_id) REFERENCES public.users(id);


--
-- Name: measurement_params measurement_params_user_updated_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_params
    ADD CONSTRAINT measurement_params_user_updated_id_fkey FOREIGN KEY (user_updated_id) REFERENCES public.users(id);


--
-- Name: measurement_reagent_lots measurement_reagent_lots_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_reagent_lots
    ADD CONSTRAINT measurement_reagent_lots_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.reagent_lots(control_code_id);


--
-- Name: measurement_reagent_lots measurement_reagent_lots_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_reagent_lots
    ADD CONSTRAINT measurement_reagent_lots_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id) ON DELETE CASCADE;


--
-- Name: measurement_sop_versions measurement_sop_versions_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_sop_versions
    ADD CONSTRAINT measurement_sop_versions_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id) ON DELETE CASCADE;


--
-- Name: measurement_sop_versions measurement_sop_versions_sop_version_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_sop_versions
    ADD CONSTRAINT measurement_sop_versions_sop_version_id_fkey FOREIGN KEY (sop_version_id) REFERENCES public.sop_versions(id);


--
-- Name: measurement_tests measurement_tests_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_tests
    ADD CONSTRAINT measurement_tests_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id) ON DELETE CASCADE;


--
-- Name: measurement_tests measurement_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_tests
    ADD CONSTRAINT measurement_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: measurement_tests measurement_tests_user_created_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_tests
    ADD CONSTRAINT measurement_tests_user_created_id_fkey FOREIGN KEY (user_created_id) REFERENCES public.users(id);


--
-- Name: measurement_tests measurement_tests_user_updated_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurement_tests
    ADD CONSTRAINT measurement_tests_user_updated_id_fkey FOREIGN KEY (user_updated_id) REFERENCES public.users(id);


--
-- Name: measurements measurements_form_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_form_id_fkey FOREIGN KEY (form_id) REFERENCES public.forms(id);


--
-- Name: measurements measurements_reception_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_reception_id_fkey FOREIGN KEY (reception_id) REFERENCES public.receptions(id);


--
-- Name: measurements measurements_user_created_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_user_created_id_fkey FOREIGN KEY (user_created_id) REFERENCES public.users(id);


--
-- Name: measurements measurements_user_reported_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_user_reported_id_fkey FOREIGN KEY (user_reported_id) REFERENCES public.users(id);


--
-- Name: measurements measurements_user_updated_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.measurements
    ADD CONSTRAINT measurements_user_updated_id_fkey FOREIGN KEY (user_updated_id) REFERENCES public.users(id);


--
-- Name: reagent_lots reagent_lots_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lots
    ADD CONSTRAINT reagent_lots_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.control_codes(id);


--
-- Name: reagent_lots reagent_lots_produced_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lots
    ADD CONSTRAINT reagent_lots_produced_by_user_id_fkey FOREIGN KEY (produced_by_user_id) REFERENCES public.users(id);


--
-- Name: reagent_lots reagent_lots_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lots
    ADD CONSTRAINT reagent_lots_status_id_fkey FOREIGN KEY (status_id) REFERENCES public.reagent_lot_statuses(id);


--
-- Name: reagent_lots reagent_lots_unit_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_lots
    ADD CONSTRAINT reagent_lots_unit_id_fkey FOREIGN KEY (unit_id) REFERENCES public.units(id);


--
-- Name: reagent_production_lots reagent_production_lots_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_production_lots
    ADD CONSTRAINT reagent_production_lots_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.reagent_lots(control_code_id);


--
-- Name: reagent_production_lots reagent_production_lots_ingredient_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_production_lots
    ADD CONSTRAINT reagent_production_lots_ingredient_control_code_id_fkey FOREIGN KEY (ingredient_control_code_id) REFERENCES public.reagent_lots(control_code_id);


--
-- Name: reagent_supplier_lot_cert_tests reagent_supplier_lot_cert_tests_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lot_cert_tests
    ADD CONSTRAINT reagent_supplier_lot_cert_tests_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.reagent_supplier_lots(control_code_id) NOT VALID;


--
-- Name: reagent_supplier_lot_cert_tests reagent_supplier_lot_cert_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lot_cert_tests
    ADD CONSTRAINT reagent_supplier_lot_cert_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id) NOT VALID;


--
-- Name: reagent_supplier_lots reagent_supplier_lots_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lots
    ADD CONSTRAINT reagent_supplier_lots_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.reagent_lots(control_code_id);


--
-- Name: reagent_supplier_lots reagent_supplier_lots_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reagent_supplier_lots
    ADD CONSTRAINT reagent_supplier_lots_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.reagent_suppliers(id);


--
-- Name: reception_tests reception_tests_reception_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reception_tests
    ADD CONSTRAINT reception_tests_reception_id_fkey FOREIGN KEY (reception_id) REFERENCES public.receptions(id);


--
-- Name: reception_tests reception_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reception_tests
    ADD CONSTRAINT reception_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: receptions receptions_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id);


--
-- Name: receptions receptions_control_code_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_control_code_id_fkey FOREIGN KEY (control_code_id) REFERENCES public.control_codes(id);


--
-- Name: receptions receptions_reception_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_reception_type_id_fkey FOREIGN KEY (type_id) REFERENCES public.reception_types(id);


--
-- Name: receptions receptions_user_received_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_user_received_id_fkey FOREIGN KEY (user_received_id) REFERENCES public.users(id);


--
-- Name: receptions receptions_user_rejected_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_user_rejected_id_fkey FOREIGN KEY (user_rejected_id) REFERENCES public.users(id);


--
-- Name: receptions receptions_user_submitted_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.receptions
    ADD CONSTRAINT receptions_user_submitted_id_fkey FOREIGN KEY (user_submitted_id) REFERENCES public.users(id);


--
-- Name: report_tests report_tests_measurement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.report_tests
    ADD CONSTRAINT report_tests_measurement_id_fkey FOREIGN KEY (measurement_id) REFERENCES public.measurements(id);


--
-- Name: report_tests report_tests_report_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.report_tests
    ADD CONSTRAINT report_tests_report_id_fkey FOREIGN KEY (report_id) REFERENCES public.reports(id) ON DELETE CASCADE;


--
-- Name: report_tests report_tests_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.report_tests
    ADD CONSTRAINT report_tests_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: reports reports_reception_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_reception_id_fkey FOREIGN KEY (reception_id) REFERENCES public.receptions(id);


--
-- Name: reports reports_report_replaced_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_report_replaced_id_fkey FOREIGN KEY (report_replaced_id) REFERENCES public.reports(id);


--
-- Name: reports reports_user_cancelled_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_user_cancelled_id_fkey FOREIGN KEY (user_cancelled_id) REFERENCES public.users(id);


--
-- Name: reports reports_user_submitted_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.reports
    ADD CONSTRAINT reports_user_submitted_id_fkey FOREIGN KEY (user_submitted_id) REFERENCES public.users(id);


--
-- Name: sop_versions sop_versions_sop_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sop_versions
    ADD CONSTRAINT sop_versions_sop_id_fkey FOREIGN KEY (sop_id) REFERENCES public.sops(id) ON DELETE CASCADE;


--
-- Name: sops sops_norm_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sops
    ADD CONSTRAINT sops_norm_id_fkey FOREIGN KEY (norm_id) REFERENCES public.norms(id) ON DELETE CASCADE;


--
-- Name: spec_test_evals spec_test_evals_spec_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_test_evals
    ADD CONSTRAINT spec_test_evals_spec_id_fkey FOREIGN KEY (spec_id) REFERENCES public.specs(id);


--
-- Name: spec_test_evals spec_test_evals_spec_id_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_test_evals
    ADD CONSTRAINT spec_test_evals_spec_id_test_id_idx_fkey FOREIGN KEY (spec_id, test_id, key_idx) REFERENCES public.spec_tests(spec_id, test_id, key_idx) ON DELETE CASCADE;


--
-- Name: spec_test_evals spec_test_evals_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_test_evals
    ADD CONSTRAINT spec_test_evals_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: spec_test_evals spec_test_evals_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_test_evals
    ADD CONSTRAINT spec_test_evals_test_id_idx_fkey FOREIGN KEY (test_id, key_idx) REFERENCES public.test_values(test_id, key_idx);


--
-- Name: spec_tests spec_tests_specs_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_tests
    ADD CONSTRAINT spec_tests_specs_id_fkey FOREIGN KEY (spec_id) REFERENCES public.specs(id) ON DELETE CASCADE;


--
-- Name: spec_tests spec_tests_test_id_idx_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_tests
    ADD CONSTRAINT spec_tests_test_id_idx_fkey FOREIGN KEY (test_id, key_idx) REFERENCES public.test_values(test_id, key_idx);


--
-- Name: spec_tests spec_tests_tests_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.spec_tests
    ADD CONSTRAINT spec_tests_tests_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id);


--
-- Name: specs specs_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.specs
    ADD CONSTRAINT specs_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(id);


--
-- Name: specs specs_spec_replaced_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.specs
    ADD CONSTRAINT specs_spec_replaced_id_fkey FOREIGN KEY (spec_replaced_id) REFERENCES public.specs(id);


--
-- Name: specs specs_user_cancelled_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.specs
    ADD CONSTRAINT specs_user_cancelled_id_fkey FOREIGN KEY (user_cancelled_id) REFERENCES public.users(id);


--
-- Name: specs specs_user_submitted_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.specs
    ADD CONSTRAINT specs_user_submitted_id_fkey FOREIGN KEY (user_submitted_id) REFERENCES public.users(id);


--
-- Name: test_equipments test_equipments_equipment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_equipments
    ADD CONSTRAINT test_equipments_equipment_id_fkey FOREIGN KEY (equipment_id) REFERENCES public.equipments(id) NOT VALID;


--
-- Name: test_equipments test_equipments_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_equipments
    ADD CONSTRAINT test_equipments_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id) ON DELETE CASCADE;


--
-- Name: test_reagents test_reagents_material_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_reagents
    ADD CONSTRAINT test_reagents_material_id_fkey FOREIGN KEY (material_id) REFERENCES public.materials(id);


--
-- Name: test_reagents test_reagents_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_reagents
    ADD CONSTRAINT test_reagents_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id) ON DELETE CASCADE;


--
-- Name: test_values test_values_test_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_values
    ADD CONSTRAINT test_values_test_id_fkey FOREIGN KEY (test_id) REFERENCES public.tests(id) ON DELETE CASCADE;


--
-- Name: test_values test_values_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_values
    ADD CONSTRAINT test_values_type_id_fkey FOREIGN KEY (type_id) REFERENCES public.value_types(id);


--
-- Name: test_values test_values_unit_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.test_values
    ADD CONSTRAINT test_values_unit_id_fkey FOREIGN KEY (unit_id) REFERENCES public.units(id);


--
-- Name: tests tests_norm_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tests
    ADD CONSTRAINT tests_norm_id_fkey FOREIGN KEY (norm_id) REFERENCES public.norms(id);


--
-- Name: tests tests_sop_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tests
    ADD CONSTRAINT tests_sop_id_fkey FOREIGN KEY (sop_id) REFERENCES public.sops(id) NOT VALID;


--
-- Name: tests tests_structure_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tests
    ADD CONSTRAINT tests_structure_type_id_fkey FOREIGN KEY (structure_type_id) REFERENCES public.test_structure_types(id);


--
-- PostgreSQL database dump complete
--

