-- Step 2, access mappings: replaces the four mapping tables from the files on MAPPINGS_STAGE.
-- Run as SECURITYADMIN by run_step2.sh --mappings, after it uploads the files that
-- `uv run wealth world` writes to pipeline/out/mappings/. Safe to rerun: each table is replaced
-- in one statement, so a rerun gives the same rows and doesn't depend on COPY's load history.
-- See design plan, Part B, Mappings.
--
-- Nothing is replaced unless all four files are on the stage with rows, because INSERT
-- OVERWRITE from a missing file would empty a table, and an empty USER_MAP hides every
-- household from every demo user. The four tables change together, in one transaction.

USE ROLE SECURITYADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

EXECUTE IMMEDIATE $$
DECLARE
  users INTEGER;
  households INTEGER;
  branches INTEGER;
  associates INTEGER;
  missing EXCEPTION (-20001, 'A mapping file is missing or empty on GOVERNANCE.ACCESS.MAPPINGS_STAGE, so no table was replaced. Run uv run wealth world, then run_step2.sh --mappings.');
BEGIN
  SELECT COUNT(*) INTO :users
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/user_map.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
  SELECT COUNT(*) INTO :households
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/advisor_household.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
  SELECT COUNT(*) INTO :branches
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/advisor_branch.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
  SELECT COUNT(*) INTO :associates
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/associate_advisor.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
  IF (users = 0 OR households = 0 OR branches = 0 OR associates = 0) THEN
    RAISE missing;
  END IF;

  BEGIN TRANSACTION;
  -- An empty field is an empty string or NULL depending on the file format; NULLIF makes it NULL either way.
  INSERT OVERWRITE INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, advisor_id, associate_id, branch_id)
  SELECT $1, $2, NULLIF($3, ''), NULLIF($4, ''), NULLIF($5, '')
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/user_map.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');

  INSERT OVERWRITE INTO GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD (advisor_id, household_id, relationship)
  SELECT $1, $2, $3
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/advisor_household.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');

  INSERT OVERWRITE INTO GOVERNANCE.ACCESS.ADVISOR_BRANCH (advisor_id, branch_id)
  SELECT $1, $2
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/advisor_branch.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');

  INSERT OVERWRITE INTO GOVERNANCE.ACCESS.ASSOCIATE_ADVISOR (associate_id, advisor_id)
  SELECT $1, $2
  FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/associate_advisor.csv (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
  COMMIT;

  RETURN 'INFO: mappings replaced: USER_MAP ' || users || ', ADVISOR_HOUSEHOLD ' || households
      || ', ADVISOR_BRANCH ' || branches || ', ASSOCIATE_ADVISOR ' || associates || ' rows';
EXCEPTION
  -- Any error leaves the four tables as they were. ROLLBACK does nothing when no transaction
  -- is open, as when a file is missing.
  WHEN OTHER THEN
    ROLLBACK;
    RAISE;
END;
$$;
