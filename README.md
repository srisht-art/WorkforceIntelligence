# Workforce Intelligence

An HR analytics platform that turns an employee dataset into privacy-protected dashboards. Python processes the data, PostgreSQL stores it and Power BI presents it.

The data is the fictional IBM HR Analytics Employee Attrition sample (1,470 records). “Nexora” in the report file names is a made-up company.

## How it works

1. **Ingest and validate** the CSV file.
2. **Process** records: classify them and group ages and tenure into bands.
3. **Aggregate and hide** small or inferable groups.
4. **Publish** a snapshot to five read-only reporting views.
5. **Report** in Power BI using those views.

The report reader role can read the five views, not the employee-level tables.

## Dashboard

### Workforce Overview
![Workforce Overview](docs/screenshots/01_overview.png)

### Attrition
![Attrition](docs/screenshots/02_attrition.png)

### Compensation & Performance
![Compensation and Performance](docs/screenshots/03_compensation.png)

### Tenure & Career
![Tenure and Career](docs/screenshots/04_tenure.png)

## Privacy rules

- Groups of 1 to 9 people are hidden.
- Extra groups are hidden where a hidden value could be worked out by subtracting published figures, including job-role and tenure-band subtotals.
- Leaver and stayer counts are both hidden when either is zero.

Hidden values appear blank. Totals and rates cover **visible groups only**, so they differ from the full dataset. The dashboard shows 1,241 people on the overview and a 17.5% attrition rate (188 of 1,074), against about 16.1% for all 1,470 records.

## Setup

You need Windows, Python 3.11 or later, PostgreSQL and Power BI Desktop.

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
Copy-Item .env.example .env
```

Create a database named `workforce_intelligence_scratch`. As a PostgreSQL superuser, run these with `psql -v ON_ERROR_STOP=1`, in order:

1. `database/migrations/M01` to `M04`
2. `database/security/00` to `03`
3. `database/migrations/M05` to `M07`

Set passwords for the service roles and `wi_report_reader`, then put the service passwords in `.env`. Never commit `.env`.

Download the dataset, save it in `data/raw/` and run:

```powershell
python -m workforce_intelligence.cli --csv "data\raw\WA_Fn-UseC_-HR-Employee-Attrition.csv"
```

Open `reports/Nexora_Workforce_Intelligence_recovery.pbip` and click **Refresh**. If loading fails with “cyclic reference”, set **Options → Current File → Data Load → Parallel loading of tables** to **One**.

## Tests

```powershell
python -m pytest tests\unit -q
.\scripts\run_p26_e2e_scratch.ps1
```

The second command runs the pipeline on a temporary copy of the database.

## Limitations

- The dataset has no dates, so it cannot show trends over time.
- The privacy checks cover known subtraction paths. They are **not proof** that no inference is possible, and this must not be used for real employee data without an independent privacy review.
- Protection costs detail. The tenure detail in particular shows only part of the workforce.
- Power BI refresh is manual. The pipeline uses a stub and records its refresh as abandoned.

## Project layout

| Folder | Contents |
|---|---|
| `src/workforce_intelligence` | Python pipeline |
| `database` | Migrations, security scripts and SQL checks |
| `reports` | Power BI project |
| `tests` | Unit and integration tests |
| `docs` | Design documents and screenshots |

## Live demo

[Open the dashboard](https://workforceintelligence-hdbgsxj9yrfugn4yslpknh.streamlit.app/). It shows a saved export of the protected views, not a live database connection.
