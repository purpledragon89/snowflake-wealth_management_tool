-- Step 2 probe: which S&P 500 companies replace the 14 whose filings lack the text the assistant reads.
-- Read-only. Run as ACCOUNTADMIN, with standard templating only, so the & in company names is kept:
--   snow sql -c wealth_admin -f snowflake/tests/probe_universe.sql --enable-templating STANDARD \
--     -D marketplace_db=SNOWFLAKE_CURATED_DATA_FREE
--
-- The filings rule, as in the design plan's Part A: a company's last two 10-Ks filed from 2024 to
-- 2026-09-09 each have Item 1A (risk factors) and Item 7 (MD&A) longer than 5,000 characters in
-- SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES. A replacement must also have:
--   - neither item over 1,000,000 characters, which means a split that swallowed the rest of the filing;
--   - a close in the listing on or before 2026-03-09, the history's first day, and one on 2026-09-09;
--   - no daily move over 40% from 2026-03-09 to 2026-09-09, the most PRICES_DAILY's test allows;
--   - its CIK confirmed by COMPANY_INDEX on a US exchange, which is where the universe's CIKs come from.
--
-- Four results, in this order:
--   1. Self-check: the filings rule fails exactly the 14 companies the design plan names.
--   2. The columns of SEC_REPORT_ATTRIBUTES and SEC_REPORT_INDEX, which result 4 assumes.
--   3. Every S&P 500 member outside the universe, one class per company, against each rule.
--   4. The 50 largest of those by market cap on 2026-09-09, with the first 14 that pass marked PICK.
-- If result 4 fails on a column name, result 2 shows the real ones: fix result 4 and run again.
--
-- The S&P 500 list is Wikipedia's "List of S&P 500 companies" at revision 1373104626, saved
-- 2026-09-04, the newest at or before 2026-09-09. Its CIKs match universe.csv for all 99 companies:
-- https://en.wikipedia.org/w/index.php?title=List_of_S%26P_500_companies&oldid=1373104626
-- Results are recorded in docs/plan-step2-data-sources.md, Part A.

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;
USE SCHEMA IDENTIFIER('<% marketplace_db %>.PUBLIC_DATA_FREE');

-- 1. Self-check, against the 99 companies in dbt/seeds/universe.csv before the swap.
WITH universe (ticker, cik) AS (
  SELECT * FROM VALUES
    ('AAPL', '0000320193'), ('ABBV', '0001551152'), ('ABT', '0000001800'), ('ACN', '0001467373'), ('ADBE', '0000796343'),
    ('AMAT', '0000006951'), ('AMD', '0000002488'), ('AMGN', '0000318154'), ('AMT', '0001053507'), ('AMZN', '0001018724'),
    ('AVGO', '0001730168'), ('AXP', '0000004962'), ('BA', '0000012927'), ('BAC', '0000070858'), ('BKNG', '0001075531'),
    ('BLK', '0002012383'), ('BMY', '0000014272'), ('BNY', '0001390777'), ('BRK-B', '0001067983'), ('C', '0000831001'),
    ('CAT', '0000018230'), ('CL', '0000021665'), ('CMCSA', '0001166691'), ('COF', '0000927628'), ('COP', '0001163165'),
    ('COST', '0000909832'), ('CRM', '0001108524'), ('CSCO', '0000858877'), ('CVS', '0000064803'), ('CVX', '0000093410'),
    ('DE', '0000315189'), ('DHR', '0000313616'), ('DIS', '0001744489'), ('DUK', '0001326160'), ('EMR', '0000032604'),
    ('FDX', '0001048911'), ('GD', '0000040533'), ('GE', '0000040545'), ('GEV', '0001996810'), ('GILD', '0000882095'),
    ('GM', '0001467858'), ('GOOGL', '0001652044'), ('GS', '0000886982'), ('HD', '0000354950'), ('IBM', '0000051143'),
    ('INTC', '0000050863'), ('INTU', '0000896878'), ('ISRG', '0001035267'), ('JNJ', '0000200406'), ('JPM', '0000019617'),
    ('KO', '0000021344'), ('LIN', '0001707925'), ('LLY', '0000059478'), ('LMT', '0000936468'), ('LOW', '0000060667'),
    ('LRCX', '0000707549'), ('MA', '0001141391'), ('MCD', '0000063908'), ('MDLZ', '0001103982'), ('MDT', '0001613103'),
    ('META', '0001326801'), ('MMM', '0000066740'), ('MO', '0000764180'), ('MRK', '0000310158'), ('MS', '0000895421'),
    ('MSFT', '0000789019'), ('MU', '0000723125'), ('NEE', '0000753308'), ('NFLX', '0001065280'), ('NKE', '0000320187'),
    ('NOW', '0001373715'), ('NVDA', '0001045810'), ('ORCL', '0001341439'), ('PEP', '0000077476'), ('PFE', '0000078003'),
    ('PG', '0000080424'), ('PLTR', '0001321655'), ('PM', '0001413329'), ('QCOM', '0000804328'), ('RTX', '0000101829'),
    ('SBUX', '0000829224'), ('SCHW', '0000316709'), ('SO', '0000092122'), ('SPG', '0001063761'), ('T', '0000732717'),
    ('TMO', '0000097745'), ('TMUS', '0001283699'), ('TSLA', '0001318605'), ('TXN', '0000097476'), ('UBER', '0001543151'),
    ('UNH', '0000731766'), ('UNP', '0000100885'), ('UPS', '0001090727'), ('USB', '0000036104'), ('V', '0001403161'),
    ('VZ', '0000732712'), ('WFC', '0000072971'), ('WMT', '0000104169'), ('XOM', '0002115436')
),
items AS (
  SELECT cik, adsh, filed_date,
         MAX(IFF(item_number ILIKE '%Item 1A', LENGTH(plaintext_content), NULL)) AS len_1a,
         MAX(IFF(item_number ILIKE '%Item 7', LENGTH(plaintext_content), NULL)) AS len_7
  FROM SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES
  WHERE form_type = '10-K'
    AND filed_date BETWEEN '2024-01-01' AND '2026-09-09'
    AND cik IN (SELECT cik FROM universe)
  GROUP BY cik, adsh, filed_date
  QUALIFY ROW_NUMBER() OVER (PARTITION BY cik ORDER BY filed_date DESC, adsh DESC) <= 2
),
coverage AS (
  SELECT u.ticker,
         COUNT_IF(i.len_1a > 5000 AND i.len_7 > 5000) = 2 AS passes,
         COALESCE(MAX(GREATEST(COALESCE(i.len_1a, 0), COALESCE(i.len_7, 0))) > 1000000, FALSE) AS over_a_million,
         u.ticker IN ('JPM', 'USB', 'WFC', 'BNY', 'IBM', 'CVX', 'DE',
                      'GE', 'INTC', 'MCD', 'C', 'MS', 'COP', 'XOM') AS expected_to_fail
  FROM universe AS u
  LEFT JOIN items AS i ON i.cik = u.cik
  GROUP BY u.ticker
)
SELECT IFF(COUNT(*) = 99 AND COUNT_IF(passes = expected_to_fail) = 0, 'PASS', 'FAIL') AS result,
       'the filings rule fails exactly the 14 the design plan names' AS check_name,
       COUNT_IF(NOT passes) AS failing,
       LISTAGG(IFF(NOT passes AND NOT expected_to_fail, ticker, NULL), ', ') AS unexpected_failures,
       LISTAGG(IFF(passes AND expected_to_fail, ticker, NULL), ', ') AS unexpected_passes,
       LISTAGG(IFF(passes AND over_a_million, ticker, NULL), ', ') AS passing_with_an_item_over_a_million
FROM coverage;

-- 2. The columns result 4 assumes: CIK, ADSH, TAG and VALUE in SEC_REPORT_ATTRIBUTES, and ADSH and
--    FILED_DATE in SEC_REPORT_INDEX.
SELECT table_name, ordinal_position, column_name, data_type
FROM INFORMATION_SCHEMA.COLUMNS
WHERE table_schema = 'PUBLIC_DATA_FREE'
  AND table_name IN ('SEC_REPORT_ATTRIBUTES', 'SEC_REPORT_INDEX')
ORDER BY table_name, ordinal_position;

-- 3. Every S&P 500 member outside the universe. Tickers are written as Wikipedia and the price view
--    write them (BRK.B); COMPANY_INDEX and Yahoo write BRK-B. FAILS is empty when a company passes.
WITH members (ticker, company, cik, in_universe) AS (
  SELECT * FROM VALUES
    ('MMM', '3M', '0000066740', TRUE),
    ('AOS', 'A. O. Smith', '0000091142', FALSE),
    ('ABT', 'Abbott Laboratories', '0000001800', TRUE),
    ('ABBV', 'AbbVie', '0001551152', TRUE),
    ('ACN', 'Accenture', '0001467373', TRUE),
    ('ADBE', 'Adobe Inc.', '0000796343', TRUE),
    ('AMD', 'Advanced Micro Devices', '0000002488', TRUE),
    ('AES', 'AES Corporation', '0000874761', FALSE),
    ('AFL', 'Aflac', '0000004977', FALSE),
    ('A', 'Agilent Technologies', '0001090872', FALSE),
    ('APD', 'Air Products', '0000002969', FALSE),
    ('ABNB', 'Airbnb', '0001559720', FALSE),
    ('AKAM', 'Akamai Technologies', '0001086222', FALSE),
    ('ALB', 'Albemarle Corporation', '0000915913', FALSE),
    ('ARE', 'Alexandria Real Estate Equities', '0001035443', FALSE),
    ('ALGN', 'Align Technology', '0001097149', FALSE),
    ('ALLE', 'Allegion', '0001579241', FALSE),
    ('LNT', 'Alliant Energy', '0000352541', FALSE),
    ('ALL', 'Allstate', '0000899051', FALSE),
    ('GOOGL', 'Alphabet Inc. (Class A)', '0001652044', TRUE),
    ('GOOG', 'Alphabet Inc. (Class C)', '0001652044', FALSE),
    ('MO', 'Altria', '0000764180', TRUE),
    ('AMZN', 'Amazon', '0001018724', TRUE),
    ('AMCR', 'Amcor', '0001748790', FALSE),
    ('AEE', 'Ameren', '0001002910', FALSE),
    ('AEP', 'American Electric Power', '0000004904', FALSE),
    ('AXP', 'American Express', '0000004962', TRUE),
    ('AIG', 'American International Group', '0000005272', FALSE),
    ('AMT', 'American Tower', '0001053507', TRUE),
    ('AWK', 'American Water Works', '0001410636', FALSE),
    ('AMP', 'Ameriprise Financial', '0000820027', FALSE),
    ('AME', 'Ametek', '0001037868', FALSE),
    ('AMGN', 'Amgen', '0000318154', TRUE),
    ('APH', 'Amphenol', '0000820313', FALSE),
    ('ADI', 'Analog Devices', '0000006281', FALSE),
    ('AON', 'Aon plc', '0000315293', FALSE),
    ('APA', 'APA Corporation', '0001841666', FALSE),
    ('APO', 'Apollo Global Management', '0001858681', FALSE),
    ('AAPL', 'Apple Inc.', '0000320193', TRUE),
    ('AMAT', 'Applied Materials', '0000006951', TRUE),
    ('APP', 'AppLovin', '0001751008', FALSE),
    ('APTV', 'Aptiv', '0001521332', FALSE),
    ('ACGL', 'Arch Capital Group', '0000947484', FALSE),
    ('ADM', 'Archer Daniels Midland', '0000007084', FALSE),
    ('ARES', 'Ares Management', '0001176948', FALSE),
    ('ANET', 'Arista Networks', '0001596532', FALSE),
    ('AJG', 'Arthur J. Gallagher & Co.', '0000354190', FALSE),
    ('AIZ', 'Assurant', '0001267238', FALSE),
    ('T', 'AT&T', '0000732717', TRUE),
    ('ATO', 'Atmos Energy', '0000731802', FALSE),
    ('ADSK', 'Autodesk', '0000769397', FALSE),
    ('ADP', 'Automatic Data Processing', '0000008670', FALSE),
    ('AZO', 'AutoZone', '0000866787', FALSE),
    ('AVY', 'Avery Dennison', '0000008818', FALSE),
    ('AXON', 'Axon Enterprise', '0001069183', FALSE),
    ('BKR', 'Baker Hughes', '0001701605', FALSE),
    ('BALL', 'Ball Corporation', '0000009389', FALSE),
    ('BAC', 'Bank of America', '0000070858', TRUE),
    ('BAX', 'Baxter International', '0000010456', FALSE),
    ('BDX', 'Becton Dickinson', '0000010795', FALSE),
    ('BRK.B', 'Berkshire Hathaway', '0001067983', TRUE),
    ('BBY', 'Best Buy', '0000764478', FALSE),
    ('TECH', 'Bio-Techne', '0000842023', FALSE),
    ('BIIB', 'Biogen', '0000875045', FALSE),
    ('BLK', 'BlackRock', '0002012383', TRUE),
    ('BX', 'Blackstone Inc.', '0001393818', FALSE),
    ('XYZ', 'Block, Inc.', '0001512673', FALSE),
    ('BNY', 'BNY Mellon', '0001390777', TRUE),
    ('BA', 'Boeing', '0000012927', TRUE),
    ('BKNG', 'Booking Holdings', '0001075531', TRUE),
    ('BSX', 'Boston Scientific', '0000885725', FALSE),
    ('BMY', 'Bristol Myers Squibb', '0000014272', TRUE),
    ('AVGO', 'Broadcom', '0001730168', TRUE),
    ('BR', 'Broadridge Financial Solutions', '0001383312', FALSE),
    ('BRO', 'Brown & Brown', '0000079282', FALSE),
    ('BF.B', 'Brown–Forman', '0000014693', FALSE),
    ('BLDR', 'Builders FirstSource', '0001316835', FALSE),
    ('BG', 'Bunge Global', '0001996862', FALSE),
    ('BXP', 'BXP, Inc.', '0001037540', FALSE),
    ('CHRW', 'C.H. Robinson', '0001043277', FALSE),
    ('CDNS', 'Cadence Design Systems', '0000813672', FALSE),
    ('CPT', 'Camden Property Trust', '0000906345', FALSE),
    ('COF', 'Capital One', '0000927628', TRUE),
    ('CAH', 'Cardinal Health', '0000721371', FALSE),
    ('CCL', 'Carnival Corporation', '0000815097', FALSE),
    ('CARR', 'Carrier Global', '0001783180', FALSE),
    ('CVNA', 'Carvana', '0001690820', FALSE),
    ('CASY', 'Casey''s', '0000726958', FALSE),
    ('CAT', 'Caterpillar Inc.', '0000018230', TRUE),
    ('CBOE', 'Cboe Global Markets', '0001374310', FALSE),
    ('CBRE', 'CBRE Group', '0001138118', FALSE),
    ('CDW', 'CDW Corporation', '0001402057', FALSE),
    ('COR', 'Cencora', '0001140859', FALSE),
    ('CNC', 'Centene Corporation', '0001071739', FALSE),
    ('CNP', 'CenterPoint Energy', '0001130310', FALSE),
    ('CF', 'CF Industries', '0001324404', FALSE),
    ('CRL', 'Charles River Laboratories', '0001100682', FALSE),
    ('SCHW', 'Charles Schwab Corporation', '0000316709', TRUE),
    ('CHTR', 'Charter Communications', '0001091667', FALSE),
    ('CVX', 'Chevron Corporation', '0000093410', TRUE),
    ('CMG', 'Chipotle Mexican Grill', '0001058090', FALSE),
    ('CB', 'Chubb Limited', '0000896159', FALSE),
    ('CHD', 'Church & Dwight', '0000313927', FALSE),
    ('CIEN', 'Ciena', '0000936395', FALSE),
    ('CI', 'Cigna', '0001739940', FALSE),
    ('CINF', 'Cincinnati Financial', '0000020286', FALSE),
    ('CTAS', 'Cintas', '0000723254', FALSE),
    ('CSCO', 'Cisco', '0000858877', TRUE),
    ('C', 'Citigroup', '0000831001', TRUE),
    ('CFG', 'Citizens Financial Group', '0000759944', FALSE),
    ('CLX', 'Clorox', '0000021076', FALSE),
    ('CME', 'CME Group', '0001156375', FALSE),
    ('CMS', 'CMS Energy', '0000811156', FALSE),
    ('KO', 'Coca-Cola Company (The)', '0000021344', TRUE),
    ('CTSH', 'Cognizant', '0001058290', FALSE),
    ('COHR', 'Coherent Corp.', '0000820318', FALSE),
    ('COIN', 'Coinbase', '0001679788', FALSE),
    ('CL', 'Colgate-Palmolive', '0000021665', TRUE),
    ('CMCSA', 'Comcast', '0001166691', TRUE),
    ('FIX', 'Comfort Systems USA', '0001035983', FALSE),
    ('COP', 'ConocoPhillips', '0001163165', TRUE),
    ('ED', 'Consolidated Edison', '0001047862', FALSE),
    ('STZ', 'Constellation Brands', '0000016918', FALSE),
    ('CEG', 'Constellation Energy', '0001868275', FALSE),
    ('COO', 'Cooper Companies (The)', '0000711404', FALSE),
    ('CPRT', 'Copart', '0000900075', FALSE),
    ('GLW', 'Corning Inc.', '0000024741', FALSE),
    ('CPAY', 'Corpay', '0001175454', FALSE),
    ('CTVA', 'Corteva', '0001755672', FALSE),
    ('CSGP', 'CoStar Group', '0001057352', FALSE),
    ('COST', 'Costco', '0000909832', TRUE),
    ('CRH', 'CRH plc', '0000849395', FALSE),
    ('CRWD', 'CrowdStrike', '0001535527', FALSE),
    ('CCI', 'Crown Castle', '0001051470', FALSE),
    ('CSX', 'CSX Corporation', '0000277948', FALSE),
    ('CMI', 'Cummins', '0000026172', FALSE),
    ('CVS', 'CVS Health', '0000064803', TRUE),
    ('DHR', 'Danaher Corporation', '0000313616', TRUE),
    ('DRI', 'Darden Restaurants', '0000940944', FALSE),
    ('DDOG', 'Datadog', '0001561550', FALSE),
    ('DVA', 'DaVita', '0000927066', FALSE),
    ('DECK', 'Deckers Brands', '0000910521', FALSE),
    ('DE', 'Deere & Company', '0000315189', TRUE),
    ('DELL', 'Dell Technologies', '0001571996', FALSE),
    ('DAL', 'Delta Air Lines', '0000027904', FALSE),
    ('DVN', 'Devon Energy', '0001090012', FALSE),
    ('DXCM', 'Dexcom', '0001093557', FALSE),
    ('FANG', 'Diamondback Energy', '0001539838', FALSE),
    ('DLR', 'Digital Realty', '0001297996', FALSE),
    ('DG', 'Dollar General', '0000029534', FALSE),
    ('DLTR', 'Dollar Tree', '0000935703', FALSE),
    ('D', 'Dominion Energy', '0000715957', FALSE),
    ('DPZ', 'Domino''s', '0001286681', FALSE),
    ('DASH', 'DoorDash', '0001792789', FALSE),
    ('DOV', 'Dover Corporation', '0000029905', FALSE),
    ('DOW', 'Dow Inc.', '0001751788', FALSE),
    ('DHI', 'D. R. Horton', '0000882184', FALSE),
    ('DTE', 'DTE Energy', '0000936340', FALSE),
    ('DUK', 'Duke Energy', '0001326160', TRUE),
    ('DD', 'DuPont', '0001666700', FALSE),
    ('ETN', 'Eaton Corporation', '0001551182', FALSE),
    ('EBAY', 'eBay Inc.', '0001065088', FALSE),
    ('ECHO', 'EchoStar', '0001415404', FALSE),
    ('ECL', 'Ecolab', '0000031462', FALSE),
    ('EIX', 'Edison International', '0000827052', FALSE),
    ('EW', 'Edwards Lifesciences', '0001099800', FALSE),
    ('ELV', 'Elevance Health', '0001156039', FALSE),
    ('EME', 'Emcor', '0000105634', FALSE),
    ('EMR', 'Emerson Electric', '0000032604', TRUE),
    ('ETR', 'Entergy', '0000065984', FALSE),
    ('EOG', 'EOG Resources', '0000821189', FALSE),
    ('EQT', 'EQT Corporation', '0000033213', FALSE),
    ('EFX', 'Equifax', '0000033185', FALSE),
    ('EQIX', 'Equinix', '0001101239', FALSE),
    ('ERIE', 'Erie Indemnity', '0000922621', FALSE),
    ('ESS', 'Essex Property Trust', '0000920522', FALSE),
    ('EL', 'Estée Lauder Companies (The)', '0001001250', FALSE),
    ('EG', 'Everest Group', '0001095073', FALSE),
    ('EVRG', 'Evergy', '0001711269', FALSE),
    ('ES', 'Eversource Energy', '0000072741', FALSE),
    ('EXC', 'Exelon', '0001109357', FALSE),
    ('EXE', 'Expand Energy', '0000895126', FALSE),
    ('EXPE', 'Expedia Group', '0001324424', FALSE),
    ('EXPD', 'Expeditors International', '0000746515', FALSE),
    ('EXR', 'Extra Space Storage', '0001289490', FALSE),
    ('XOM', 'ExxonMobil', '0002115436', TRUE),
    ('FFIV', 'F5, Inc.', '0001048695', FALSE),
    ('FDS', 'FactSet', '0001013237', FALSE),
    ('FICO', 'Fair Isaac', '0000814547', FALSE),
    ('FAST', 'Fastenal', '0000815556', FALSE),
    ('FRT', 'Federal Realty Investment Trust', '0000034903', FALSE),
    ('FDX', 'FedEx', '0001048911', TRUE),
    ('FDXF', 'FedEx Freight', '0002082247', FALSE),
    ('FERG', 'Ferguson Enterprises', '0002011641', FALSE),
    ('FIS', 'Fidelity National Information Services', '0001136893', FALSE),
    ('FITB', 'Fifth Third Bancorp', '0000035527', FALSE),
    ('FSLR', 'First Solar', '0001274494', FALSE),
    ('FE', 'FirstEnergy', '0001031296', FALSE),
    ('FISV', 'Fiserv', '0000798354', FALSE),
    ('FLEX', 'Flex Ltd.', '0000866374', FALSE),
    ('F', 'Ford Motor Company', '0000037996', FALSE),
    ('FTNT', 'Fortinet', '0001262039', FALSE),
    ('FTV', 'Fortive', '0001659166', FALSE),
    ('FOXA', 'Fox Corporation (Class A)', '0001754301', FALSE),
    ('FOX', 'Fox Corporation (Class B)', '0001754301', FALSE),
    ('BEN', 'Franklin Resources', '0000038777', FALSE),
    ('FCX', 'Freeport-McMoRan', '0000831259', FALSE),
    ('GRMN', 'Garmin', '0001121788', FALSE),
    ('IT', 'Gartner', '0000749251', FALSE),
    ('GE', 'GE Aerospace', '0000040545', TRUE),
    ('GEHC', 'GE HealthCare', '0001932393', FALSE),
    ('GEV', 'GE Vernova', '0001996810', TRUE),
    ('GEN', 'Gen Digital', '0000849399', FALSE),
    ('GNRC', 'Generac', '0001474735', FALSE),
    ('GD', 'General Dynamics', '0000040533', TRUE),
    ('GIS', 'General Mills', '0000040704', FALSE),
    ('GM', 'General Motors', '0001467858', TRUE),
    ('GPC', 'Genuine Parts Company', '0000040987', FALSE),
    ('GILD', 'Gilead Sciences', '0000882095', TRUE),
    ('GPN', 'Global Payments', '0001123360', FALSE),
    ('GL', 'Globe Life', '0000320335', FALSE),
    ('GDDY', 'GoDaddy', '0001609711', FALSE),
    ('GS', 'Goldman Sachs', '0000886982', TRUE),
    ('HAL', 'Halliburton', '0000045012', FALSE),
    ('HIG', 'Hartford (The)', '0000874766', FALSE),
    ('HAS', 'Hasbro', '0000046080', FALSE),
    ('HCA', 'HCA Healthcare', '0000860730', FALSE),
    ('DOC', 'Healthpeak Properties', '0000765880', FALSE),
    ('HSIC', 'Henry Schein', '0001000228', FALSE),
    ('HSY', 'Hershey Company (The)', '0000047111', FALSE),
    ('HPE', 'Hewlett Packard Enterprise', '0001645590', FALSE),
    ('HLT', 'Hilton Worldwide', '0001585689', FALSE),
    ('HD', 'Home Depot (The)', '0000354950', TRUE),
    ('HONA', 'Honeywell Aerospace', '0002089271', FALSE),
    ('HON', 'Honeywell Technologies', '0000773840', FALSE),
    ('HRL', 'Hormel Foods', '0000048465', FALSE),
    ('HST', 'Host Hotels & Resorts', '0001070750', FALSE),
    ('HWM', 'Howmet Aerospace', '0000004281', FALSE),
    ('HPQ', 'HP Inc.', '0000047217', FALSE),
    ('HUBB', 'Hubbell Incorporated', '0000048898', FALSE),
    ('HUM', 'Humana', '0000049071', FALSE),
    ('HBAN', 'Huntington Bancshares', '0000049196', FALSE),
    ('HII', 'Huntington Ingalls Industries', '0001501585', FALSE),
    ('IBM', 'IBM', '0000051143', TRUE),
    ('IEX', 'IDEX Corporation', '0000832101', FALSE),
    ('IDXX', 'Idexx Laboratories', '0000874716', FALSE),
    ('ITW', 'Illinois Tool Works', '0000049826', FALSE),
    ('INCY', 'Incyte', '0000879169', FALSE),
    ('IR', 'Ingersoll Rand', '0001699150', FALSE),
    ('PODD', 'Insulet Corporation', '0001145197', FALSE),
    ('INTC', 'Intel', '0000050863', TRUE),
    ('IBKR', 'Interactive Brokers', '0001381197', FALSE),
    ('ICE', 'Intercontinental Exchange', '0001571949', FALSE),
    ('IFF', 'International Flavors & Fragrances', '0000051253', FALSE),
    ('IP', 'International Paper', '0000051434', FALSE),
    ('INTU', 'Intuit', '0000896878', TRUE),
    ('ISRG', 'Intuitive Surgical', '0001035267', TRUE),
    ('IVZ', 'Invesco', '0000914208', FALSE),
    ('INVH', 'Invitation Homes', '0001687229', FALSE),
    ('IQV', 'IQVIA', '0001478242', FALSE),
    ('IRM', 'Iron Mountain', '0001020569', FALSE),
    ('JBHT', 'J.B. Hunt', '0000728535', FALSE),
    ('JBL', 'Jabil', '0000898293', FALSE),
    ('JKHY', 'Jack Henry & Associates', '0000779152', FALSE),
    ('J', 'Jacobs Solutions', '0000052988', FALSE),
    ('JNJ', 'Johnson & Johnson', '0000200406', TRUE),
    ('JCI', 'Johnson Controls', '0000833444', FALSE),
    ('JPM', 'JPMorgan Chase', '0000019617', TRUE),
    ('KVUE', 'Kenvue', '0001944048', FALSE),
    ('KDP', 'Keurig Dr Pepper', '0001418135', FALSE),
    ('KEY', 'KeyCorp', '0000091576', FALSE),
    ('KEYS', 'Keysight Technologies', '0001601046', FALSE),
    ('KMB', 'Kimberly-Clark', '0000055785', FALSE),
    ('KIM', 'Kimco Realty', '0000879101', FALSE),
    ('KMI', 'Kinder Morgan', '0001506307', FALSE),
    ('KKR', 'KKR & Co.', '0001404912', FALSE),
    ('KLAC', 'KLA Corporation', '0000319201', FALSE),
    ('KHC', 'Kraft Heinz', '0001637459', FALSE),
    ('KR', 'Kroger', '0000056873', FALSE),
    ('LHX', 'L3Harris', '0000202058', FALSE),
    ('LH', 'Labcorp', '0000920148', FALSE),
    ('LRCX', 'Lam Research', '0000707549', TRUE),
    ('LVS', 'Las Vegas Sands', '0001300514', FALSE),
    ('LDOS', 'Leidos', '0001336920', FALSE),
    ('LEN', 'Lennar', '0000920760', FALSE),
    ('LII', 'Lennox International', '0001069202', FALSE),
    ('LLY', 'Lilly (Eli)', '0000059478', TRUE),
    ('LIN', 'Linde plc', '0001707925', TRUE),
    ('LYV', 'Live Nation Entertainment', '0001335258', FALSE),
    ('LMT', 'Lockheed Martin', '0000936468', TRUE),
    ('L', 'Loews Corporation', '0000060086', FALSE),
    ('LOW', 'Lowe''s', '0000060667', TRUE),
    ('LULU', 'Lululemon Athletica', '0001397187', FALSE),
    ('LITE', 'Lumentum', '0001633978', FALSE),
    ('LYB', 'LyondellBasell', '0001489393', FALSE),
    ('MTB', 'M&T Bank', '0000036270', FALSE),
    ('MPC', 'Marathon Petroleum', '0001510295', FALSE),
    ('MAR', 'Marriott International', '0001048286', FALSE),
    ('MRSH', 'Marsh McLennan', '0000062709', FALSE),
    ('MLM', 'Martin Marietta Materials', '0000916076', FALSE),
    ('MRVL', 'Marvell Technology', '0001835632', FALSE),
    ('MAS', 'Masco', '0000062996', FALSE),
    ('MA', 'Mastercard', '0001141391', TRUE),
    ('MKC', 'McCormick & Company', '0000063754', FALSE),
    ('MCD', 'McDonald''s', '0000063908', TRUE),
    ('MCK', 'McKesson Corporation', '0000927653', FALSE),
    ('MDT', 'Medtronic', '0001613103', TRUE),
    ('MRK', 'Merck & Co.', '0000310158', TRUE),
    ('META', 'Meta Platforms', '0001326801', TRUE),
    ('MET', 'MetLife', '0001099219', FALSE),
    ('MTD', 'Mettler Toledo', '0001037646', FALSE),
    ('MGM', 'MGM Resorts', '0000789570', FALSE),
    ('MCHP', 'Microchip Technology', '0000827054', FALSE),
    ('MU', 'Micron Technology', '0000723125', TRUE),
    ('MSFT', 'Microsoft', '0000789019', TRUE),
    ('MAA', 'Mid-America Apartment Communities', '0000912595', FALSE),
    ('MRNA', 'Moderna', '0001682852', FALSE),
    ('TAP', 'Molson Coors Beverage Company', '0000024545', FALSE),
    ('MDLZ', 'Mondelez International', '0001103982', TRUE),
    ('MPWR', 'Monolithic Power Systems', '0001280452', FALSE),
    ('MNST', 'Monster Beverage', '0000865752', FALSE),
    ('MCO', 'Moody''s Corporation', '0001059556', FALSE),
    ('MS', 'Morgan Stanley', '0000895421', TRUE),
    ('MOS', 'Mosaic Company (The)', '0001285785', FALSE),
    ('MSI', 'Motorola Solutions', '0000068505', FALSE),
    ('MSCI', 'MSCI', '0001408198', FALSE),
    ('NDAQ', 'Nasdaq, Inc.', '0001120193', FALSE),
    ('NTAP', 'NetApp', '0001002047', FALSE),
    ('NFLX', 'Netflix', '0001065280', TRUE),
    ('NEM', 'Newmont', '0001164727', FALSE),
    ('NWSA', 'News Corp (Class A)', '0001564708', FALSE),
    ('NWS', 'News Corp (Class B)', '0001564708', FALSE),
    ('NEE', 'NextEra Energy', '0000753308', TRUE),
    ('NKE', 'Nike, Inc.', '0000320187', TRUE),
    ('NI', 'NiSource', '0001111711', FALSE),
    ('NDSN', 'Nordson Corporation', '0000072331', FALSE),
    ('NSC', 'Norfolk Southern', '0000702165', FALSE),
    ('NTRS', 'Northern Trust', '0000073124', FALSE),
    ('NOC', 'Northrop Grumman', '0001133421', FALSE),
    ('NCLH', 'Norwegian Cruise Line Holdings', '0001513761', FALSE),
    ('NRG', 'NRG Energy', '0001013871', FALSE),
    ('NUE', 'Nucor', '0000073309', FALSE),
    ('NVDA', 'Nvidia', '0001045810', TRUE),
    ('NVR', 'NVR, Inc.', '0000906163', FALSE),
    ('NXPI', 'NXP Semiconductors', '0001413447', FALSE),
    ('ORLY', 'O''Reilly Automotive', '0000898173', FALSE),
    ('OXY', 'Occidental Petroleum', '0000797468', FALSE),
    ('ODFL', 'Old Dominion', '0000878927', FALSE),
    ('OMC', 'Omnicom Group', '0000029989', FALSE),
    ('ON', 'ON Semiconductor', '0001097864', FALSE),
    ('OKE', 'Oneok', '0001039684', FALSE),
    ('ORCL', 'Oracle Corporation', '0001341439', TRUE),
    ('OTIS', 'Otis Worldwide', '0001781335', FALSE),
    ('PCAR', 'Paccar', '0000075362', FALSE),
    ('PKG', 'Packaging Corporation of America', '0000075677', FALSE),
    ('PLTR', 'Palantir Technologies', '0001321655', TRUE),
    ('PANW', 'Palo Alto Networks', '0001327567', FALSE),
    ('PSKY', 'Paramount Skydance Corporation', '0002041610', FALSE),
    ('PH', 'Parker Hannifin', '0000076334', FALSE),
    ('PAYX', 'Paychex', '0000723531', FALSE),
    ('PYPL', 'PayPal', '0001633917', FALSE),
    ('PNR', 'Pentair', '0000077360', FALSE),
    ('PEP', 'PepsiCo', '0000077476', TRUE),
    ('PFE', 'Pfizer', '0000078003', TRUE),
    ('PCG', 'PG&E Corporation', '0001004980', FALSE),
    ('PM', 'Philip Morris International', '0001413329', TRUE),
    ('PSX', 'Phillips 66', '0001534701', FALSE),
    ('PNW', 'Pinnacle West Capital', '0000764622', FALSE),
    ('PNC', 'PNC Financial Services', '0000713676', FALSE),
    ('PPG', 'PPG Industries', '0000079879', FALSE),
    ('PPL', 'PPL Corporation', '0000922224', FALSE),
    ('PFG', 'Principal Financial Group', '0001126328', FALSE),
    ('PG', 'Procter & Gamble', '0000080424', TRUE),
    ('PGR', 'Progressive Corporation', '0000080661', FALSE),
    ('PLD', 'Prologis', '0001045609', FALSE),
    ('PRU', 'Prudential Financial', '0001137774', FALSE),
    ('PEG', 'Public Service Enterprise Group', '0000788784', FALSE),
    ('PTC', 'PTC Inc.', '0000857005', FALSE),
    ('PSA', 'Public Storage', '0001393311', FALSE),
    ('PHM', 'PulteGroup', '0000822416', FALSE),
    ('PWR', 'Quanta Services', '0001050915', FALSE),
    ('QCOM', 'Qualcomm', '0000804328', TRUE),
    ('DGX', 'Quest Diagnostics', '0001022079', FALSE),
    ('Q', 'Qnity Electronics', '0002058873', FALSE),
    ('RL', 'Ralph Lauren Corporation', '0001037038', FALSE),
    ('RJF', 'Raymond James Financial', '0000720005', FALSE),
    ('RDDT', 'Reddit', '0001713445', FALSE),
    ('RTX', 'RTX Corporation', '0000101829', TRUE),
    ('O', 'Realty Income', '0000726728', FALSE),
    ('REG', 'Regency Centers', '0000910606', FALSE),
    ('REGN', 'Regeneron Pharmaceuticals', '0000872589', FALSE),
    ('RF', 'Regions Financial Corporation', '0001281761', FALSE),
    ('RSG', 'Republic Services', '0001060391', FALSE),
    ('RMD', 'ResMed', '0000943819', FALSE),
    ('RVTY', 'Revvity', '0000031791', FALSE),
    ('HOOD', 'Robinhood Markets', '0001783879', FALSE),
    ('ROK', 'Rockwell Automation', '0001024478', FALSE),
    ('ROL', 'Rollins, Inc.', '0000084839', FALSE),
    ('ROP', 'Roper Technologies', '0000882835', FALSE),
    ('ROST', 'Ross Stores', '0000745732', FALSE),
    ('RCL', 'Royal Caribbean Group', '0000884887', FALSE),
    ('SPGI', 'S&P Global', '0000064040', FALSE),
    ('CRM', 'Salesforce', '0001108524', TRUE),
    ('SNDK', 'Sandisk', '0002023554', FALSE),
    ('SBAC', 'SBA Communications', '0001034054', FALSE),
    ('SLB', 'Schlumberger', '0000087347', FALSE),
    ('STX', 'Seagate Technology', '0001137789', FALSE),
    ('SRE', 'Sempra', '0001032208', FALSE),
    ('NOW', 'ServiceNow', '0001373715', TRUE),
    ('SHW', 'Sherwin-Williams', '0000089800', FALSE),
    ('SPG', 'Simon Property Group', '0001063761', TRUE),
    ('SWKS', 'Skyworks Solutions', '0000004127', FALSE),
    ('SJM', 'J.M. Smucker Company (The)', '0000091419', FALSE),
    ('SW', 'Smurfit Westrock', '0002005951', FALSE),
    ('SNA', 'Snap-on', '0000091440', FALSE),
    ('SOLV', 'Solventum', '0001964738', FALSE),
    ('SO', 'Southern Company', '0000092122', TRUE),
    ('LUV', 'Southwest Airlines', '0000092380', FALSE),
    ('SWK', 'Stanley Black & Decker', '0000093556', FALSE),
    ('SBUX', 'Starbucks', '0000829224', TRUE),
    ('STT', 'State Street Corporation', '0000093751', FALSE),
    ('STLD', 'Steel Dynamics', '0001022671', FALSE),
    ('STE', 'Steris', '0001757898', FALSE),
    ('SYK', 'Stryker Corporation', '0000310764', FALSE),
    ('SMCI', 'Supermicro', '0001375365', FALSE),
    ('SYF', 'Synchrony Financial', '0001601712', FALSE),
    ('SNPS', 'Synopsys', '0000883241', FALSE),
    ('SYY', 'Sysco', '0000096021', FALSE),
    ('TMUS', 'T-Mobile US', '0001283699', TRUE),
    ('TROW', 'T. Rowe Price', '0001113169', FALSE),
    ('TTWO', 'Take-Two Interactive', '0000946581', FALSE),
    ('TPR', 'Tapestry, Inc.', '0001116132', FALSE),
    ('TRGP', 'Targa Resources', '0001389170', FALSE),
    ('TGT', 'Target Corporation', '0000027419', FALSE),
    ('TEL', 'TE Connectivity', '0001385157', FALSE),
    ('TDY', 'Teledyne Technologies', '0001094285', FALSE),
    ('TER', 'Teradyne', '0000097210', FALSE),
    ('TSLA', 'Tesla, Inc.', '0001318605', TRUE),
    ('TXN', 'Texas Instruments', '0000097476', TRUE),
    ('TPL', 'Texas Pacific Land Corporation', '0001811074', FALSE),
    ('TXT', 'Textron', '0000217346', FALSE),
    ('TMO', 'Thermo Fisher Scientific', '0000097745', TRUE),
    ('TJX', 'TJX Companies', '0000109198', FALSE),
    ('TKO', 'TKO Group Holdings', '0001973266', FALSE),
    ('TTD', 'Trade Desk (The)', '0001671933', FALSE),
    ('TSCO', 'Tractor Supply', '0000916365', FALSE),
    ('TT', 'Trane Technologies', '0001466258', FALSE),
    ('TDG', 'TransDigm Group', '0001260221', FALSE),
    ('TRV', 'Travelers Companies (The)', '0000086312', FALSE),
    ('TRMB', 'Trimble Inc.', '0000864749', FALSE),
    ('TFC', 'Truist Financial', '0000092230', FALSE),
    ('TYL', 'Tyler Technologies', '0000860731', FALSE),
    ('TSN', 'Tyson Foods', '0000100493', FALSE),
    ('USB', 'U.S. Bancorp', '0000036104', TRUE),
    ('UBER', 'Uber', '0001543151', TRUE),
    ('UDR', 'UDR, Inc.', '0000074208', FALSE),
    ('ULTA', 'Ulta Beauty', '0001403568', FALSE),
    ('UNP', 'Union Pacific Corporation', '0000100885', TRUE),
    ('UAL', 'United Airlines Holdings', '0000100517', FALSE),
    ('UPS', 'United Parcel Service', '0001090727', TRUE),
    ('URI', 'United Rentals', '0001067701', FALSE),
    ('UNH', 'UnitedHealth Group', '0000731766', TRUE),
    ('UHS', 'Universal Health Services', '0000352915', FALSE),
    ('VLO', 'Valero Energy', '0001035002', FALSE),
    ('VEEV', 'Veeva Systems', '0001393052', FALSE),
    ('VTR', 'Ventas', '0000740260', FALSE),
    ('VLTO', 'Veralto', '0001967680', FALSE),
    ('VRSN', 'Verisign', '0001014473', FALSE),
    ('VRSK', 'Verisk Analytics', '0001442145', FALSE),
    ('VZ', 'Verizon', '0000732712', TRUE),
    ('VRTX', 'Vertex Pharmaceuticals', '0000875320', FALSE),
    ('VRT', 'Vertiv', '0001674101', FALSE),
    ('VTRS', 'Viatris', '0001792044', FALSE),
    ('VICI', 'Vici Properties', '0001705696', FALSE),
    ('V', 'Visa Inc.', '0001403161', TRUE),
    ('VST', 'Vistra Corp', '0001692819', FALSE),
    ('VMRK', 'Vivmark Residential', '0000906107', FALSE),
    ('VMC', 'Vulcan Materials Company', '0001396009', FALSE),
    ('WRB', 'W. R. Berkley Corporation', '0000011544', FALSE),
    ('GWW', 'W. W. Grainger', '0000277135', FALSE),
    ('WAB', 'Wabtec', '0000943452', FALSE),
    ('WMT', 'Walmart', '0000104169', TRUE),
    ('DIS', 'Walt Disney Company (The)', '0001744489', TRUE),
    ('WBD', 'Warner Bros. Discovery', '0001437107', FALSE),
    ('WM', 'Waste Management', '0000823768', FALSE),
    ('WAT', 'Waters Corporation', '0001000697', FALSE),
    ('WEC', 'WEC Energy Group', '0000783325', FALSE),
    ('WFC', 'Wells Fargo', '0000072971', TRUE),
    ('WELL', 'Welltower', '0000766704', FALSE),
    ('WST', 'West Pharmaceutical Services', '0000105770', FALSE),
    ('WDC', 'Western Digital', '0000106040', FALSE),
    ('WY', 'Weyerhaeuser', '0000106535', FALSE),
    ('WSM', 'Williams-Sonoma, Inc.', '0000719955', FALSE),
    ('WMB', 'Williams Companies', '0000107263', FALSE),
    ('WTW', 'Willis Towers Watson', '0001140536', FALSE),
    ('WDAY', 'Workday, Inc.', '0001327811', FALSE),
    ('WYNN', 'Wynn Resorts', '0001174922', FALSE),
    ('XEL', 'Xcel Energy', '0000072903', FALSE),
    ('XYL', 'Xylem Inc.', '0001524472', FALSE),
    ('YUM', 'Yum! Brands', '0001041061', FALSE),
    ('ZBRA', 'Zebra Technologies', '0000877212', FALSE),
    ('ZBH', 'Zimmer Biomet', '0001136869', FALSE),
    ('ZTS', 'Zoetis', '0001555280', FALSE)
),
candidates AS (
  SELECT ticker, company, cik
  FROM members
  WHERE cik NOT IN (SELECT cik FROM members WHERE in_universe)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY cik ORDER BY company ILIKE '%(Class A)%' DESC, ticker) = 1
),
items AS (
  SELECT cik, adsh, filed_date,
         MAX(IFF(item_number ILIKE '%Item 1A', LENGTH(plaintext_content), NULL)) AS len_1a,
         MAX(IFF(item_number ILIKE '%Item 7', LENGTH(plaintext_content), NULL)) AS len_7
  FROM SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES
  WHERE form_type = '10-K'
    AND filed_date BETWEEN '2024-01-01' AND '2026-09-09'
    AND cik IN (SELECT cik FROM candidates)
  GROUP BY cik, adsh, filed_date
  QUALIFY ROW_NUMBER() OVER (PARTITION BY cik ORDER BY filed_date DESC, adsh DESC) <= 2
),
coverage AS (
  SELECT cik,
         COUNT(*) AS ten_ks,
         COUNT_IF(len_1a > 5000 AND len_7 > 5000) AS with_both_items,
         MIN(LEAST(COALESCE(len_1a, 0), COALESCE(len_7, 0))) AS shortest_item,
         MAX(GREATEST(COALESCE(len_1a, 0), COALESCE(len_7, 0))) AS longest_item
  FROM items
  GROUP BY cik
),
closes AS (
  SELECT ticker, date, value AS close
  FROM STOCK_PRICE_TIMESERIES
  WHERE variable_name = 'Post-Market Close'
    AND ticker IN (SELECT ticker FROM candidates)
    AND date <= '2026-09-09'
),
moves AS (
  SELECT ticker, date, ABS(close / LAG(close) OVER (PARTITION BY ticker ORDER BY date) - 1) AS move
  FROM closes
  WHERE date >= '2026-03-01'
),
prices AS (
  SELECT ticker, MIN(date) AS first_close, MAX(IFF(date = '2026-09-09', close, NULL)) AS close_2026_09_09
  FROM closes
  GROUP BY ticker
),
largest_moves AS (
  SELECT ticker, MAX(move) AS largest_move
  FROM moves
  WHERE date >= '2026-03-09'
  GROUP BY ticker
),
listed AS (
  SELECT REPLACE(primary_ticker, '-', '.') AS ticker, LISTAGG(DISTINCT cik, ', ') AS listing_cik
  FROM COMPANY_INDEX
  WHERE primary_exchange_code IN ('NYS', 'NAS')
    AND primary_ticker IN (SELECT REPLACE(ticker, '.', '-') FROM candidates)
  GROUP BY 1
)
SELECT c.ticker, c.company, c.cik, l.listing_cik,
       COALESCE(v.ten_ks, 0) AS ten_ks, COALESCE(v.with_both_items, 0) AS with_both_items,
       v.shortest_item, v.longest_item,
       p.first_close, p.close_2026_09_09, ROUND(m.largest_move, 3) AS largest_move,
       NULLIF(ARRAY_TO_STRING(ARRAY_CONSTRUCT_COMPACT(
         IFF(COALESCE(v.with_both_items, 0) < 2, 'filings', NULL),
         IFF(v.longest_item > 1000000, 'item over a million', NULL),
         IFF(p.first_close IS NULL OR p.first_close > '2026-03-09', 'first close', NULL),
         IFF(p.close_2026_09_09 IS NULL, 'no close on 2026-09-09', NULL),
         IFF(m.largest_move > 0.4, 'move over 40%', NULL),
         IFF(l.listing_cik IS DISTINCT FROM c.cik, 'CIK', NULL)
       ), ', '), '') AS fails
FROM candidates AS c
LEFT JOIN coverage AS v ON v.cik = c.cik
LEFT JOIN prices AS p ON p.ticker = c.ticker
LEFT JOIN largest_moves AS m ON m.ticker = c.ticker
LEFT JOIN listed AS l ON l.ticker = c.ticker
ORDER BY c.ticker;

SET candidates_query = LAST_QUERY_ID();

-- 4. Market cap on 2026-09-09: the shares outstanding on the cover of the latest report filed on or
--    before that day (dei:EntityCommonStockSharesOutstanding, summed across share classes), times
--    that day's close. Approximate for companies with several classes at different prices.
WITH candidates AS (
  SELECT * FROM TABLE(RESULT_SCAN($candidates_query))
),
shares AS (
  SELECT a.cik, i.filed_date, SUM(DISTINCT a.value) AS shares_outstanding
  FROM SEC_REPORT_ATTRIBUTES AS a
  JOIN SEC_REPORT_INDEX AS i ON i.adsh = a.adsh
  WHERE a.tag = 'EntityCommonStockSharesOutstanding'
    AND a.cik IN (SELECT cik FROM candidates)
    AND i.filed_date <= '2026-09-09'
  GROUP BY a.cik, a.adsh, i.filed_date
  QUALIFY ROW_NUMBER() OVER (PARTITION BY a.cik ORDER BY i.filed_date DESC, a.adsh DESC) = 1
),
ranked AS (
  SELECT c.ticker, c.company, c.cik, c.fails, c.close_2026_09_09,
         s.shares_outstanding, s.filed_date AS shares_filed,
         s.shares_outstanding * c.close_2026_09_09 AS market_cap,
         ROW_NUMBER() OVER (ORDER BY s.shares_outstanding * c.close_2026_09_09 DESC NULLS LAST) AS size_rank
  FROM candidates AS c
  LEFT JOIN shares AS s ON s.cik = c.cik
)
SELECT size_rank, ticker, company, cik,
       ROUND(market_cap / 1e9, 1) AS market_cap_billions,
       shares_outstanding, shares_filed, close_2026_09_09,
       IFF(fails IS NULL
           AND SUM(IFF(fails IS NULL, 1, 0)) OVER (ORDER BY size_rank ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) <= 14,
           'PICK', NULL) AS pick,
       fails
FROM ranked
QUALIFY size_rank <= 50
ORDER BY size_rank;
