" The guard: what may reach the database, and nothing else.
"
" This is the security boundary of the whole tool (spec 037 §3). The statement
" runs as native SQL on the application's own connection, so the database will
" execute whatever gets past here with the application's full rights. Which is
" why this class recognises the grammar it permits and refuses everything else,
" rather than scanning for words it dislikes: a blacklist loses to the first
" construct nobody thought of, and HANA SQL is a large language.
"
" No database, no UI, no authorisations. Everything here is a function of the
" statement text, which is what lets the whole of it be tested in ABAP Unit.
CLASS zcl_sqlr_guard DEFINITION PUBLIC FINAL CREATE PUBLIC.

  PUBLIC SECTION.

    " A table or view the statement reads. Offset and length are kept so the
    " client rewriter can splice at exactly the right place and a refusal can
    " point at the text rather than describe it.
    TYPES: BEGIN OF ty_source,
             name    TYPE string,
             alias   TYPE string,
             " Whether the author wrote an alias. The client rewriter needs to
             " know: it replaces the name with a derived table, and a derived
             " table must carry a name -- so it supplies one when the statement
             " did not, and leaves the author's alone when it did.
             aliased TYPE abap_bool,
             offset  TYPE i,
             length  TYPE i,
           END OF ty_source.
    TYPES tt_source TYPE STANDARD TABLE OF ty_source WITH EMPTY KEY.

    " The three-part answer: what we were doing, why it stopped, what to do.
    TYPES: BEGIN OF ty_diag,
             code TYPE string,
             what TYPE string,
             why  TYPE string,
             fix  TYPE string,
           END OF ty_diag.

    TYPES: BEGIN OF ty_result,
             ok      TYPE abap_bool,
             sources TYPE tt_source,
             ctes    TYPE string_table,
             diag    TYPE ty_diag,
           END OF ty_result.

    "! Reads a statement and says whether it may run, and what it reads.
    "! Never raises: a refusal is a result with ok = abap_false and a diagnosis.
    CLASS-METHODS check
      IMPORTING iv_sql           TYPE string
      RETURNING VALUE(rs_result) TYPE ty_result.

    "! The statement as the database is to receive it: comments removed,
    "! everything else as typed. ADBC's placeholder parser does not know SQL
    "! comments and counts every quote mark, so one apostrophe in a comment
    "! read as an unclosed literal and the statement failed. Literals and
    "! quoted names pass through untouched -- a -- inside quotes is data. A
    "! block comment becomes one space, so the words either side stay apart,
    "! as the guard reads them. Run after check( ), which has already refused
    "! an unclosed literal or comment; given one, the rest is kept as it is.
    CLASS-METHODS without_comments
      IMPORTING iv_sql        TYPE string
      RETURNING VALUE(rv_sql) TYPE string.

  PRIVATE SECTION.

    CONSTANTS c_word_start TYPE string
      VALUE 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_#$'.
    CONSTANTS c_word_rest TYPE string
      VALUE 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_#$0123456789'.
    CONSTANTS c_digits TYPE string VALUE '0123456789'.
    " The punctuation and operator characters SQL is written with. Outside a
    " string literal or a quoted name -- both consumed before the tokeniser
    " reaches its catch-all -- every character of a statement is a word, a
    " digit or one of these. A character that is none of them (a full-width
    " semicolon and the rest of the separator look-alikes, say) is refused
    " rather than skipped, so a confusable cannot slip a second clause past a
    " scan that simply steps over what it does not recognise.
    CONSTANTS c_punct TYPE string VALUE '!#$%&()*+,-./:;<=>?@[]^_{|}~'.

    " Kinds of token. A literal keeps no content: once a string is recognised
    " it can never be read as syntax again, which is what makes a semicolon or
    " a keyword inside quotes harmless.
    CONSTANTS: BEGIN OF c_kind,
                 word   TYPE c LENGTH 1 VALUE 'W',
                 quoted TYPE c LENGTH 1 VALUE 'Q',
                 lit    TYPE c LENGTH 1 VALUE 'L',
                 num    TYPE c LENGTH 1 VALUE 'N',
                 punct  TYPE c LENGTH 1 VALUE 'P',
               END OF c_kind.

    TYPES: BEGIN OF ty_token,
             kind   TYPE c LENGTH 1,
             value  TYPE string,
             upper  TYPE string,
             offset TYPE i,
             length TYPE i,
             depth  TYPE i,
           END OF ty_token.
    TYPES tt_token TYPE STANDARD TABLE OF ty_token WITH EMPTY KEY.

    " Everything that is not a read. Over-refusing is the safe direction: a
    " column genuinely called SET can be written "SET" and comes through as a
    " quoted identifier.
    CLASS-METHODS forbidden_words RETURNING VALUE(rt_words) TYPE string_table.

    " Where a FROM clause stops. Anything in this list, at the FROM's own
    " bracket depth, ends the list of sources.
    "
    " ON and USING are deliberately NOT here. They open a join condition, and
    " the clause carries on afterwards: in
    "   FROM a JOIN b ON a.x = b.x, c
    " the c is a third source, and a scan that stopped at ON would never see
    " it -- so the allow-list would never be asked about it. That is one
    " way a table gets read without being approved, and a test exists for it.
    " FOR, WITH and OFFSET are not here either: the clause can carry on after
    " them. Whether a word in this list really ends it, ENDS_CLAUSE decides.
    CLASS-METHODS clause_enders RETURNING VALUE(rt_words) TYPE string_table.

    " Words that may follow a source without being its alias. The enders, plus
    " the join words: "JOIN marc ON ..." must not read ON as the alias of marc.
    CLASS-METHODS alias_stoppers RETURNING VALUE(rt_words) TYPE string_table.

    " Where a WITH name hides a table: after its own body (from its own start
    " with RECURSIVE) up to the end of the bracket level it was written on.
    " Everywhere else the same name is a table, and HANA reads it as one.
    TYPES: BEGIN OF ty_scope,
             name TYPE string,
             from TYPE i,
             to   TYPE i,
           END OF ty_scope.
    TYPES tt_scope TYPE STANDARD TABLE OF ty_scope WITH EMPTY KEY.

    " Whether the word at this position really ends the FROM clause. LEFT( )
    " is a function, and WINDOW can be an alias or a column: a scan that
    " stopped there would never see the table after the next comma.
    CLASS-METHODS ends_clause
      IMPORTING it_tokens      TYPE tt_token
                iv_index       TYPE i
      RETURNING VALUE(rv_ends) TYPE abap_bool.

    " Whether the bracket at this position in a FROM list holds a query. A
    " bracket around tables or a join would hide names from the allow-list.
    CLASS-METHODS holds_query
      IMPORTING it_tokens     TYPE tt_token
                iv_index      TYPE i
      RETURNING VALUE(rv_yes) TYPE abap_bool.

    CLASS-METHODS tokenize
      IMPORTING iv_sql       TYPE string
      EXPORTING et_tokens    TYPE tt_token
                es_diag      TYPE ty_diag
      RETURNING VALUE(rv_ok) TYPE abap_bool.

    CLASS-METHODS collect_ctes
      IMPORTING it_tokens      TYPE tt_token
      RETURNING VALUE(rt_ctes) TYPE tt_scope.

    CLASS-METHODS collect_sources
      IMPORTING it_tokens    TYPE tt_token
                it_ctes      TYPE tt_scope
      EXPORTING et_sources   TYPE tt_source
                es_diag      TYPE ty_diag
      RETURNING VALUE(rv_ok) TYPE abap_bool.

    CLASS-METHODS refuse
      IMPORTING iv_code          TYPE string
                iv_what          TYPE string
                iv_why           TYPE string
                iv_fix           TYPE string
      RETURNING VALUE(rs_result) TYPE ty_result.

ENDCLASS.


CLASS zcl_sqlr_guard IMPLEMENTATION.

  METHOD check.

    DATA lt_tokens TYPE tt_token.
    DATA ls_diag   TYPE ty_diag.

    IF iv_sql IS INITIAL.
      rs_result = refuse(
        iv_code = 'EMPTY'
        iv_what = 'Checking the statement.'
        iv_why  = 'There is no statement to check.'
        iv_fix  = 'Type a SELECT and check it again.' ).
      RETURN.
    ENDIF.

    " 1. Tokenise. Comments and literals stop being syntax here.
    IF tokenize( EXPORTING iv_sql    = iv_sql
                 IMPORTING et_tokens = lt_tokens
                           es_diag   = ls_diag ) = abap_false.
      rs_result-diag = ls_diag.
      RETURN.
    ENDIF.

    IF lt_tokens IS INITIAL.
      rs_result = refuse(
        iv_code = 'EMPTY'
        iv_what = 'Checking the statement.'
        iv_why  = 'The statement is only comments and whitespace.'
        iv_fix  = 'Type a SELECT and check it again.' ).
      RETURN.
    ENDIF.

    " 2. One statement. A semicolon inside a literal is not a semicolon, which
    "    is why this runs after tokenising rather than on the raw text.
    LOOP AT lt_tokens INTO DATA(ls_semi) WHERE kind = 'P' AND value = ';'.
      DATA(lv_index) = sy-tabix.
      IF lv_index < lines( lt_tokens ).
        rs_result = refuse(
          iv_code = 'SECOND_STATEMENT'
          iv_what = 'Checking the statement.'
          iv_why  = |A second statement was found after the semicolon at position { ls_semi-offset }.|
          iv_fix  = 'This tool runs one SELECT at a time. Remove everything after the semicolon.' ).
        RETURN.
      ENDIF.
      DELETE lt_tokens INDEX lv_index.
    ENDLOOP.

    " 3. The first keyword. Leading brackets are allowed: a statement may open
    "    with (SELECT ...) UNION (SELECT ...).
    DATA ls_first TYPE ty_token.
    LOOP AT lt_tokens INTO DATA(ls_scan).
      IF ls_scan-kind = 'P' AND ls_scan-value = '('.
        CONTINUE.
      ENDIF.
      ls_first = ls_scan.
      EXIT.
    ENDLOOP.
    IF ls_first-kind <> 'W' OR ( ls_first-upper <> 'SELECT' AND ls_first-upper <> 'WITH' ).
      rs_result = refuse(
        iv_code = 'NOT_A_SELECT'
        iv_what = 'Checking the statement.'
        iv_why  = |A statement has to begin with SELECT or WITH, and this one begins with { ls_first-value }.|
        iv_fix  = 'This tool reads; it does not write. Only SELECT statements run here.' ).
      RETURN.
    ENDIF.

    " 4. Constructs that are not reads. The whitelist above is the mechanism;
    "    this is the belt to its braces.
    DATA(lt_forbidden) = forbidden_words( ).
    LOOP AT lt_tokens INTO DATA(ls_token) WHERE kind = 'W'.
      READ TABLE lt_forbidden TRANSPORTING NO FIELDS WITH KEY table_line = ls_token-upper.
      IF sy-subrc = 0.
        rs_result = refuse(
          iv_code = 'FORBIDDEN'
          iv_what = 'Checking the statement.'
          iv_why  = |{ ls_token-value } at position { ls_token-offset } is not part of a read.|
          iv_fix  = 'Remove it. If it is meant to be a column or table name, write it in double quotes.' ).
        RETURN.
      ENDIF.
    ENDLOOP.

    " 5 and 6. What the statement reads.
    DATA(lt_scopes) = collect_ctes( lt_tokens ).
    LOOP AT lt_scopes INTO DATA(ls_scope).
      APPEND ls_scope-name TO rs_result-ctes.
    ENDLOOP.

    IF collect_sources( EXPORTING it_tokens  = lt_tokens
                                  it_ctes    = lt_scopes
                        IMPORTING et_sources = rs_result-sources
                                  es_diag    = ls_diag ) = abap_false.
      CLEAR: rs_result-sources, rs_result-ctes.
      rs_result-diag = ls_diag.
      RETURN.
    ENDIF.

    IF rs_result-sources IS INITIAL.
      rs_result = refuse(
        iv_code = 'NO_SOURCE'
        iv_what = 'Checking the statement.'
        iv_why  = 'The statement reads no table at all.'
        iv_fix  = 'A report has to read something. Add a FROM clause.' ).
      RETURN.
    ENDIF.

    rs_result-ok = abap_true.

  ENDMETHOD.


  METHOD without_comments.

    DATA(lv_len) = strlen( iv_sql ).
    DATA(lv_lf)  = cl_abap_char_utilities=>newline.
    DATA(lv_cr)  = cl_abap_char_utilities=>cr_lf(1).
    DATA lv_i    TYPE i VALUE 0.
    DATA lv_from TYPE i VALUE 0.

    " Copied a stretch at a time: from lv_from up to the start of whatever
    " is dropped, then on past it.
    WHILE lv_i < lv_len.
      DATA(lv_c) = iv_sql+lv_i(1).

      " A literal or a quoted name, doubled quotes and all, stays as it is.
      IF lv_c = `'` OR lv_c = `"`.
        DATA(lv_quote) = lv_c.
        lv_i = lv_i + 1.
        WHILE lv_i < lv_len.
          IF iv_sql+lv_i(1) = lv_quote.
            IF lv_i + 2 <= lv_len AND iv_sql+lv_i(1) = lv_quote AND iv_sql+lv_i(2) = |{ lv_quote }{ lv_quote }|.
              lv_i = lv_i + 2.
              CONTINUE.
            ENDIF.
            lv_i = lv_i + 1.
            EXIT.
          ENDIF.
          lv_i = lv_i + 1.
        ENDWHILE.
        CONTINUE.
      ENDIF.

      " A line comment goes; the line break that ends it stays.
      IF lv_c = '-' AND lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '--'.
        rv_sql = rv_sql && substring( val = iv_sql off = lv_from len = lv_i - lv_from ).
        WHILE lv_i < lv_len AND iv_sql+lv_i(1) <> lv_lf AND iv_sql+lv_i(1) <> lv_cr.
          lv_i = lv_i + 1.
        ENDWHILE.
        lv_from = lv_i.
        CONTINUE.
      ENDIF.

      " A block comment, nested ones counted, becomes one space.
      IF lv_c = '/' AND lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '/*'.
        rv_sql = rv_sql && substring( val = iv_sql off = lv_from len = lv_i - lv_from ) && ` `.
        DATA(lv_nest) = 1.
        lv_i = lv_i + 2.
        WHILE lv_i < lv_len AND lv_nest > 0.
          IF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '/*'.
            lv_nest = lv_nest + 1.
            lv_i = lv_i + 2.
          ELSEIF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '*/'.
            lv_nest = lv_nest - 1.
            lv_i = lv_i + 2.
          ELSE.
            lv_i = lv_i + 1.
          ENDIF.
        ENDWHILE.
        lv_from = lv_i.
        CONTINUE.
      ENDIF.

      lv_i = lv_i + 1.
    ENDWHILE.

    rv_sql = rv_sql && substring( val = iv_sql off = lv_from len = lv_len - lv_from ).

  ENDMETHOD.


  METHOD tokenize.

    DATA lv_i     TYPE i VALUE 0.
    DATA lv_depth TYPE i VALUE 0.
    DATA lv_start TYPE i.
    DATA lv_name  TYPE string.
    DATA ls_token TYPE ty_token.

    rv_ok = abap_true.
    CLEAR: et_tokens, es_diag.

    DATA(lv_len) = strlen( iv_sql ).
    DATA(lv_lf)  = cl_abap_char_utilities=>newline.
    DATA(lv_cr)  = cl_abap_char_utilities=>cr_lf(1).
    DATA(lv_tab) = cl_abap_char_utilities=>horizontal_tab.

    WHILE lv_i < lv_len.

      DATA(lv_c) = iv_sql+lv_i(1).

      " Whitespace, including the line breaks a pasted statement is full of.
      IF lv_c = ` ` OR lv_c = lv_tab OR lv_c = lv_lf OR lv_c = lv_cr.
        lv_i = lv_i + 1.
        CONTINUE.
      ENDIF.

      " A line comment runs to the end of the line and is dropped whole.
      IF lv_c = '-' AND lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '--'.
        WHILE lv_i < lv_len AND iv_sql+lv_i(1) <> lv_lf AND iv_sql+lv_i(1) <> lv_cr.
          lv_i = lv_i + 1.
        ENDWHILE.
        CONTINUE.
      ENDIF.

      " A block comment, counted rather than searched for, so that a nested
      " one cannot end the outer comment early and let text out.
      IF lv_c = '/' AND lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '/*'.
        DATA(lv_nest) = 1.
        lv_start = lv_i.
        lv_i = lv_i + 2.
        WHILE lv_i < lv_len AND lv_nest > 0.
          IF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '/*'.
            lv_nest = lv_nest + 1.
            lv_i = lv_i + 2.
          ELSEIF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '*/'.
            lv_nest = lv_nest - 1.
            lv_i = lv_i + 2.
          ELSE.
            lv_i = lv_i + 1.
          ENDIF.
        ENDWHILE.
        IF lv_nest > 0.
          es_diag-code = 'UNTERMINATED_COMMENT'.
          es_diag-what = 'Reading the statement.'.
          es_diag-why  = |The comment opened at position { lv_start } is never closed.|.
          es_diag-fix  = 'Close it with */ and check again.'.
          rv_ok = abap_false.
          RETURN.
        ENDIF.
        CONTINUE.
      ENDIF.

      " A string literal. Its contents are thrown away: whatever a person put
      " between the quotes, it is data and can never be syntax.
      IF lv_c = `'`.
        lv_start = lv_i.
        lv_i = lv_i + 1.
        DATA(lv_closed) = abap_false.
        WHILE lv_i < lv_len.
          IF iv_sql+lv_i(1) = `'`.
            IF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = `''`.
              lv_i = lv_i + 2.
              CONTINUE.
            ENDIF.
            lv_i = lv_i + 1.
            lv_closed = abap_true.
            EXIT.
          ENDIF.
          lv_i = lv_i + 1.
        ENDWHILE.
        IF lv_closed = abap_false.
          es_diag-code = 'UNTERMINATED_LITERAL'.
          es_diag-what = 'Reading the statement.'.
          es_diag-why  = |The text opened with a quote at position { lv_start } is never closed.|.
          es_diag-fix  = 'Close the quote and check again.'.
          rv_ok = abap_false.
          RETURN.
        ENDIF.
        CLEAR ls_token.
        ls_token-kind   = 'L'.
        ls_token-value  = `'...'`.
        ls_token-upper  = `'...'`.
        ls_token-offset = lv_start.
        ls_token-length = lv_i - lv_start.
        ls_token-depth  = lv_depth.
        APPEND ls_token TO et_tokens.
        CONTINUE.
      ENDIF.

      " A quoted identifier keeps its text: it names something.
      IF lv_c = '"'.
        lv_start = lv_i.
        lv_i = lv_i + 1.
        CLEAR lv_name.
        lv_closed = abap_false.
        WHILE lv_i < lv_len.
          IF iv_sql+lv_i(1) = '"'.
            IF lv_i + 2 <= lv_len AND iv_sql+lv_i(2) = '""'.
              lv_name = lv_name && '"'.
              lv_i = lv_i + 2.
              CONTINUE.
            ENDIF.
            lv_i = lv_i + 1.
            lv_closed = abap_true.
            EXIT.
          ENDIF.
          lv_name = lv_name && iv_sql+lv_i(1).
          lv_i = lv_i + 1.
        ENDWHILE.
        IF lv_closed = abap_false.
          es_diag-code = 'UNTERMINATED_NAME'.
          es_diag-what = 'Reading the statement.'.
          es_diag-why  = |The name opened with a double quote at position { lv_start } is never closed.|.
          es_diag-fix  = 'Close the double quote and check again.'.
          rv_ok = abap_false.
          RETURN.
        ENDIF.
        CLEAR ls_token.
        ls_token-kind   = 'Q'.
        ls_token-value  = lv_name.
        ls_token-upper  = to_upper( lv_name ).
        ls_token-offset = lv_start.
        ls_token-length = lv_i - lv_start.
        ls_token-depth  = lv_depth.
        APPEND ls_token TO et_tokens.
        CONTINUE.
      ENDIF.

      " A namespaced name: /BIC/AZ... A slash anywhere else is division.
      IF lv_c = '/' AND lv_i + 1 < lv_len AND substring( val = iv_sql off = lv_i + 1 len = 1 ) CA c_word_start.
        lv_start = lv_i.
        lv_i = lv_i + 1.
        WHILE lv_i < lv_len AND ( iv_sql+lv_i(1) CA c_word_rest OR iv_sql+lv_i(1) = '/' ).
          lv_i = lv_i + 1.
        ENDWHILE.
        CLEAR ls_token.
        ls_token-kind   = 'W'.
        ls_token-value  = substring( val = iv_sql off = lv_start len = lv_i - lv_start ).
        ls_token-upper  = to_upper( ls_token-value ).
        ls_token-offset = lv_start.
        ls_token-length = lv_i - lv_start.
        ls_token-depth  = lv_depth.
        APPEND ls_token TO et_tokens.
        CONTINUE.
      ENDIF.

      " A word: keyword or identifier. Which of the two it is, is decided by
      " where it sits, not here.
      IF lv_c CA c_word_start.
        lv_start = lv_i.
        WHILE lv_i < lv_len AND iv_sql+lv_i(1) CA c_word_rest.
          lv_i = lv_i + 1.
        ENDWHILE.
        CLEAR ls_token.
        ls_token-kind   = 'W'.
        ls_token-value  = substring( val = iv_sql off = lv_start len = lv_i - lv_start ).
        ls_token-upper  = to_upper( ls_token-value ).
        ls_token-offset = lv_start.
        ls_token-length = lv_i - lv_start.
        ls_token-depth  = lv_depth.
        APPEND ls_token TO et_tokens.
        CONTINUE.
      ENDIF.

      IF lv_c CA c_digits.
        lv_start = lv_i.
        WHILE lv_i < lv_len AND ( iv_sql+lv_i(1) CA c_digits OR iv_sql+lv_i(1) = '.' ).
          lv_i = lv_i + 1.
        ENDWHILE.
        CLEAR ls_token.
        ls_token-kind   = 'N'.
        ls_token-value  = substring( val = iv_sql off = lv_start len = lv_i - lv_start ).
        ls_token-upper  = ls_token-value.
        ls_token-offset = lv_start.
        ls_token-length = lv_i - lv_start.
        ls_token-depth  = lv_depth.
        APPEND ls_token TO et_tokens.
        CONTINUE.
      ENDIF.

      " A character that is not recognised SQL punctuation has no place
      " outside a quoted literal or name, and those are already dealt with.
      " Refuse it rather than carry it as a token nobody reads: it is how a
      " look-alike separator would otherwise pass unseen.
      IF lv_c CA c_punct.
      ELSE.
        es_diag-code = 'UNEXPECTED_CHAR'.
        es_diag-what = 'Reading the statement.'.
        es_diag-why  = |An unexpected character at position { lv_i } is not part of SQL syntax.|.
        es_diag-fix  = 'Remove it. Outside of quoted text, only plain SQL punctuation is read.'.
        rv_ok = abap_false.
        CLEAR et_tokens.
        RETURN.
      ENDIF.

      " Everything else is one punctuation character. Depth is carried on the
      " token so the FROM clause can be read at its own bracket level.
      CLEAR ls_token.
      ls_token-kind   = 'P'.
      ls_token-value  = lv_c.
      ls_token-upper  = lv_c.
      ls_token-offset = lv_i.
      ls_token-length = 1.
      IF lv_c = '('.
        ls_token-depth = lv_depth.
        lv_depth = lv_depth + 1.
      ELSEIF lv_c = ')'.
        lv_depth = lv_depth - 1.
        ls_token-depth = lv_depth.
      ELSE.
        ls_token-depth = lv_depth.
      ENDIF.
      APPEND ls_token TO et_tokens.
      lv_i = lv_i + 1.

    ENDWHILE.

    IF lv_depth <> 0.
      DATA lv_direction TYPE string.
      IF lv_depth > 0.
        lv_direction = 'too few closing brackets'.
      ELSE.
        lv_direction = 'too many closing brackets'.
      ENDIF.
      es_diag-code = 'UNBALANCED'.
      es_diag-what = 'Reading the statement.'.
      es_diag-why  = |The brackets do not balance: { lv_direction }.|.
      es_diag-fix  = 'Balance the brackets and check again.'.
      rv_ok = abap_false.
      CLEAR et_tokens.
    ENDIF.

  ENDMETHOD.


  METHOD collect_ctes.

    " The names a WITH clause introduces. They look like tables in a FROM and
    " are not: they are the statement's own, and checking them against the
    " allow-list would refuse a legitimate query. What they read is checked,
    " because their own FROM clauses are scanned like any other.
    "
    " A CTE is introduced only in the header of a WITH clause:
    "   WITH [RECURSIVE] name AS ( body ) [ , name AS ( body ) ]... <query>
    " so the scan starts at each WITH keyword, stays at that WITH's own
    " bracket depth, and takes name/AS/( groups one after another, stepping
    " over each parenthesised body to the comma that would introduce the
    " next. It stops at the main query. The earlier version matched the
    " name/AS/( shape wherever it sat, so a FROM-list entry written
    " "t AS ( x )" was read as a CTE and the table t never reached the
    " allow-list. The shape alone is not enough; the position is what counts.
    DATA(lv_total) = lines( it_tokens ).

    LOOP AT it_tokens INTO DATA(ls_with) WHERE kind = 'W' AND ( upper = 'WITH' OR upper = 'RECURSIVE' ).

      " RECURSIVE opens a header only after WITH. On its own it is reached
      " through the WITH that precedes it, so skip it as a starting point.
      IF ls_with-upper = 'RECURSIVE'.
        CONTINUE.
      ENDIF.

      DATA(lv_depth) = ls_with-depth.
      DATA(lv_j)     = sy-tabix + 1.

      " Step over a RECURSIVE that follows WITH.
      DATA(lv_recursive) = abap_false.
      IF lv_j <= lv_total AND it_tokens[ lv_j ]-kind = 'W' AND it_tokens[ lv_j ]-upper = 'RECURSIVE'.
        lv_recursive = abap_true.
        lv_j = lv_j + 1.
      ENDIF.

      " Take name AS ( body ) groups, comma-separated, at the header's depth.
      WHILE lv_j + 2 <= lv_total.
        DATA(ls_name) = it_tokens[ lv_j ].
        DATA(ls_as)   = it_tokens[ lv_j + 1 ].
        DATA(ls_open) = it_tokens[ lv_j + 2 ].
        IF NOT ( ls_name-kind = 'W' AND ls_name-depth = lv_depth
                 AND ls_as-kind = 'W' AND ls_as-upper = 'AS'
                 AND ls_open-kind = 'P' AND ls_open-value = '(' AND ls_open-depth = lv_depth ).
          EXIT.
        ENDIF.

        " On past the body: its own closing bracket is the next ) back at the
        " header's depth; the brackets inside it sit deeper and are skipped.
        lv_j = lv_j + 3.
        WHILE lv_j <= lv_total.
          DATA(ls_b) = it_tokens[ lv_j ].
          lv_j = lv_j + 1.
          IF ls_b-kind = 'P' AND ls_b-value = ')' AND ls_b-depth = lv_depth.
            EXIT.
          ENDIF.
        ENDWHILE.

        " Inside its own body the name is still the table: WITH mara AS
        " ( SELECT ... FROM mara ) reads the real MARA, and the allow-list
        " has to hear about it.
        DATA(ls_scope) = VALUE ty_scope( name = ls_name-upper from = ls_b-offset to = 2147483647 ).
        IF lv_recursive = abap_true.
          ls_scope-from = ls_name-offset.
        ENDIF.
        LOOP AT it_tokens INTO DATA(ls_end) FROM lv_j WHERE depth < lv_depth.
          ls_scope-to = ls_end-offset.
          EXIT.
        ENDLOOP.
        APPEND ls_scope TO rt_ctes.

        " Another CTE follows only across a comma at the header's depth.
        " Anything else is the main query, and the header is done.
        IF lv_j <= lv_total AND it_tokens[ lv_j ]-kind = 'P'
           AND it_tokens[ lv_j ]-value = ',' AND it_tokens[ lv_j ]-depth = lv_depth.
          lv_j = lv_j + 1.
          CONTINUE.
        ENDIF.
        EXIT.
      ENDWHILE.

    ENDLOOP.

  ENDMETHOD.


  METHOD collect_sources.

    DATA ls_source TYPE ty_source.

    rv_ok = abap_true.
    CLEAR: et_sources, es_diag.

    DATA(lt_enders)   = clause_enders( ).
    DATA(lt_stoppers) = alias_stoppers( ).
    DATA(lv_total)    = lines( it_tokens ).

    " Every FROM and every JOIN, at every depth, including the ones inside a
    " WITH clause or three subqueries down.
    LOOP AT it_tokens INTO DATA(ls_from) WHERE kind = 'W' AND ( upper = 'FROM' OR upper = 'JOIN' ).

      DATA(lv_at)     = sy-tabix.
      DATA(lv_depth)  = ls_from-depth.
      DATA(lv_expect) = abap_true.
      DATA(lv_j)      = lv_at + 1.

      WHILE lv_j <= lv_total.

        DATA(ls_n) = it_tokens[ lv_j ].

        " Out of the clause: a closing bracket below our level ends it.
        IF ls_n-depth < lv_depth.
          EXIT.
        ENDIF.

        IF ls_n-depth = lv_depth AND ls_n-kind = 'W'.
          READ TABLE lt_enders TRANSPORTING NO FIELDS WITH KEY table_line = ls_n-upper.
          IF sy-subrc = 0 AND ends_clause( it_tokens = it_tokens iv_index = lv_j ) = abap_true.
            EXIT.
          ENDIF.
        ENDIF.

        IF lv_expect = abap_true.

          IF ls_n-kind = 'P' AND ls_n-value = '('.
            " A derived table. Its own FROM is found by this same loop. Any
            " other bracket is refused: HANA accepts ( marc b JOIN mard c ON
            " ... ) here, and nothing would report MARC.
            IF holds_query( it_tokens = it_tokens iv_index = lv_j ) = abap_false.
              es_diag-code = 'UNREADABLE_SOURCE'.
              es_diag-what = 'Checking the statement.'.
              es_diag-why  = |The bracket at position { ls_n-offset } in the FROM clause does not hold a query.|.
              es_diag-fix  = 'Write the tables and joins without that bracket, or make it a SELECT of its own.'.
              rv_ok = abap_false.
              RETURN.
            ENDIF.
            lv_expect = abap_false.

          ELSEIF ls_n-kind = 'W' OR ls_n-kind = 'Q'.

            " A schema qualification is refused rather than stripped: the
            " allow-list names tables, and a schema is how a system table gets
            " read past a list that never mentioned it.
            IF lv_j < lv_total.
              DATA(ls_after) = it_tokens[ lv_j + 1 ].
              IF ls_after-kind = 'P' AND ls_after-value = '.'.
                es_diag-code = 'SCHEMA_QUALIFIED'.
                es_diag-what = 'Checking the statement.'.
                es_diag-why  = |{ ls_n-value } at position { ls_n-offset } names a schema.|.
                es_diag-fix  = 'Name the table on its own. This tool reads the tables on its list, in this system.'.
                rv_ok = abap_false.
                RETURN.
              ENDIF.
              IF ls_after-kind = 'P' AND ls_after-value = '('.
                es_diag-code = 'TABLE_FUNCTION'.
                es_diag-what = 'Checking the statement.'.
                es_diag-why  = |{ ls_n-value } at position { ls_n-offset } is read as a function, not a table.|.
                es_diag-fix  = 'This tool reads tables and views. Rewrite the query without the function.'.
                rv_ok = abap_false.
                RETURN.
              ENDIF.
            ENDIF.

            CLEAR ls_source.
            ls_source-name   = ls_n-upper.
            ls_source-offset = ls_n-offset.
            ls_source-length = ls_n-length.

            " An alias, with or without AS. A join word is not an alias, or
            " "JOIN marc ON ..." would call the table's alias ON.
            IF lv_j < lv_total.
              DATA(ls_next) = it_tokens[ lv_j + 1 ].
              IF ls_next-kind = 'W' AND ls_next-upper = 'AS' AND lv_j + 1 < lv_total.
                " AS has to be followed by a name. If it is not -- an opening
                " bracket, say -- the statement is malformed and will fail its
                " own parse; the guard leaves the source named, takes no alias
                " from the wrong token, and reads on. The client rewriter
                " relies on a real alias, so a bracket must never become one.
                DATA(ls_alias) = it_tokens[ lv_j + 2 ].
                IF ls_alias-kind = 'W' OR ls_alias-kind = 'Q'.
                  ls_source-alias   = ls_alias-upper.
                  ls_source-aliased = abap_true.
                  lv_j = lv_j + 2.
                ENDIF.
              ELSEIF ls_next-kind = 'W'.
                READ TABLE lt_stoppers TRANSPORTING NO FIELDS WITH KEY table_line = ls_next-upper.
                IF sy-subrc <> 0.
                  ls_source-alias   = ls_next-upper.
                  ls_source-aliased = abap_true.
                  lv_j = lv_j + 1.
                ENDIF.
              ENDIF.
            ENDIF.

            IF ls_source-alias IS INITIAL.
              ls_source-alias = ls_source-name.
            ENDIF.

            " A name the WITH clause introduced is not a table.
            " A name in quotes is compared as written: "mara" is not MARA.
            DATA(lv_written) = COND string( WHEN ls_n-kind = 'Q' THEN ls_n-value ELSE ls_n-upper ).
            DATA(lv_is_cte)  = abap_false.
            LOOP AT it_ctes TRANSPORTING NO FIELDS WHERE name = lv_written
                                                     AND from < ls_n-offset AND to > ls_n-offset.
              lv_is_cte = abap_true.
              EXIT.
            ENDLOOP.
            IF lv_is_cte = abap_false.
              APPEND ls_source TO et_sources.
            ENDIF.

            lv_expect = abap_false.

          ELSE.
            es_diag-code = 'UNREADABLE_SOURCE'.
            es_diag-what = 'Checking the statement.'.
            es_diag-why  = |What is read at position { ls_n-offset } could not be identified as a table.|.
            es_diag-fix  = 'Rewrite that part of the FROM clause. A guard that guesses is not a guard, so this one refuses.'.
            rv_ok = abap_false.
            RETURN.
          ENDIF.

        ELSEIF ls_n-depth = lv_depth AND ls_n-kind = 'P' AND ls_n-value = ','.
          " Another source in the same clause -- including one that follows a
          " join condition, which is why ON does not end this scan.
          lv_expect = abap_true.

        ELSEIF ls_n-depth = lv_depth AND ls_n-kind = 'W' AND ls_n-upper = 'JOIN'.
          " Handled by this same LOOP when it reaches that JOIN.
          EXIT.
        ENDIF.

        lv_j = lv_j + 1.

      ENDWHILE.

    ENDLOOP.

    " In the order of the text, which the nesting above does not give.
    SORT et_sources BY offset.

  ENDMETHOD.


  METHOD ends_clause.

    rv_ends = abap_true.

    " What stands before it: after an operator, a point or a word that wants
    " an operand, this is a column or a function, not the next clause.
    DATA(ls_before) = it_tokens[ iv_index - 1 ].
    IF ls_before-kind = 'P' AND ls_before-value <> ')'.
      rv_ends = abap_false.
      RETURN.
    ENDIF.
    IF ls_before-kind = 'W' AND ( ls_before-upper = 'ON' OR ls_before-upper = 'AND' OR ls_before-upper = 'OR'
                               OR ls_before-upper = 'NOT' OR ls_before-upper = 'LIKE' OR ls_before-upper = 'BETWEEN'
                               OR ls_before-upper = 'WHEN' OR ls_before-upper = 'THEN' OR ls_before-upper = 'ELSE'
                               OR ls_before-upper = 'CASE' OR ls_before-upper = 'ESCAPE' ).
      rv_ends = abap_false.
      RETURN.
    ENDIF.

    " What stands after it: no clause begins with a comma, a point or a
    " comparison, or is followed by ON. Then it was an alias.
    IF iv_index < lines( it_tokens ).
      DATA(ls_after) = it_tokens[ iv_index + 1 ].
      IF ( ls_after-kind = 'P' AND ls_after-value CA ',.=<>!|' )
         OR ( ls_after-kind = 'W' AND ( ls_after-upper = 'ON' OR ls_after-upper = 'USING' ) ).
        rv_ends = abap_false.
      ENDIF.
    ENDIF.

  ENDMETHOD.


  METHOD holds_query.

    DATA(lv_total) = lines( it_tokens ).
    DATA(lv_at)    = iv_index.

    WHILE lv_at < lv_total.

      DATA(ls_open)  = it_tokens[ lv_at ].
      DATA(ls_first) = it_tokens[ lv_at + 1 ].

      IF ls_first-kind = 'W' AND ( ls_first-upper = 'SELECT' OR ls_first-upper = 'WITH' ).
        rv_yes = abap_true.
        RETURN.
      ENDIF.
      IF ls_first-kind <> 'P' OR ls_first-value <> '('.
        RETURN.
      ENDIF.

      " ( ( SELECT ... ) UNION ( SELECT ... ) ) is a query. ( ( SELECT ... )
      " a JOIN marc b ... ) is a join in a bracket. What follows the inner
      " bracket tells them apart.
      LOOP AT it_tokens INTO DATA(ls_close) FROM lv_at + 2
           WHERE kind = 'P' AND value = ')' AND depth = ls_first-depth.
        DATA(lv_next) = sy-tabix + 1.
        EXIT.
      ENDLOOP.
      IF sy-subrc <> 0 OR lv_next > lv_total.
        RETURN.
      ENDIF.
      DATA(ls_next) = it_tokens[ lv_next ].
      IF NOT ( ( ls_next-kind = 'P' AND ls_next-value = ')' AND ls_next-depth = ls_open-depth )
            OR ( ls_next-kind = 'W' AND ( ls_next-upper = 'UNION' OR ls_next-upper = 'INTERSECT'
                                       OR ls_next-upper = 'EXCEPT' OR ls_next-upper = 'MINUS' ) ) ).
        RETURN.
      ENDIF.

      lv_at = lv_at + 1.

    ENDWHILE.

  ENDMETHOD.


  METHOD forbidden_words.
    rt_words = VALUE #(
      ( `INSERT` ) ( `UPDATE` ) ( `DELETE` ) ( `MERGE` ) ( `UPSERT` ) ( `REPLACE` )
      ( `TRUNCATE` ) ( `DROP` ) ( `CREATE` ) ( `ALTER` ) ( `RENAME` )
      ( `GRANT` ) ( `REVOKE` ) ( `CALL` ) ( `EXEC` ) ( `EXECUTE` )
      ( `DO` ) ( `BEGIN` ) ( `DECLARE` ) ( `PROCEDURE` ) ( `FUNCTION` ) ( `TRIGGER` )
      ( `COMMIT` ) ( `ROLLBACK` ) ( `SAVEPOINT` ) ( `LOCK` ) ( `UNLOCK` )
      ( `IMPORT` ) ( `EXPORT` ) ( `SET` ) ( `CONNECT` ) ( `DISCONNECT` )
      ( `INTO` ) ( `SCHEMA` ) ( `SYNONYM` ) ( `SEQUENCE` ) ( `SYSTEM` )
      ( `WORKLOAD` ) ( `ADMIN` ) ( `PASSWORD` ) ( `USER` ) ( `ROLE` ) ).
  ENDMETHOD.


  METHOD clause_enders.
    rt_words = VALUE #(
      ( `WHERE` ) ( `GROUP` ) ( `HAVING` ) ( `ORDER` ) ( `LIMIT` )
      ( `UNION` ) ( `INTERSECT` ) ( `EXCEPT` ) ( `MINUS` ) ( `WINDOW` )
      ( `SELECT` )
      ( `INNER` ) ( `LEFT` ) ( `RIGHT` ) ( `FULL` ) ( `CROSS` ) ( `OUTER` ) ( `NATURAL` ) ).
  ENDMETHOD.


  METHOD alias_stoppers.
    rt_words = clause_enders( ).
    APPEND `FOR` TO rt_words.
    APPEND `WITH` TO rt_words.
    APPEND `ON` TO rt_words.
    APPEND `USING` TO rt_words.
    APPEND `JOIN` TO rt_words.
  ENDMETHOD.


  METHOD refuse.
    rs_result-ok        = abap_false.
    rs_result-diag-code = iv_code.
    rs_result-diag-what = iv_what.
    rs_result-diag-why  = iv_why.
    rs_result-diag-fix  = iv_fix.
  ENDMETHOD.

ENDCLASS.
