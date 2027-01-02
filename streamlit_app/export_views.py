"""Export the five privacy-protected reporting views to CSV, using the report reader role."""

import getpass
from pathlib import Path

import psycopg

VIEWS = {
    "workforce_overview": "department, job_level, gender, age_band, headcount, attrition_yes_count, attrition_no_count",
    "attrition_by_role": "department, job_role, headcount, attrition_yes_count, attrition_no_count",
    "attrition_by_tenure": "department, tenure_band, headcount, attrition_yes_count, attrition_no_count",
    "compensation_performance": "department, job_role, performance_rating, eligible_employee_count, mean_monthly_income, median_monthly_income",
    "tenure_career_development": "department, job_role, tenure_band, headcount, mean_years_at_company, mean_years_since_last_promotion",
}


def main() -> None:
    out = Path(__file__).parent / "data"
    out.mkdir(exist_ok=True)
    password = getpass.getpass("PostgreSQL password for postgres: ")
    with psycopg.connect(host="127.0.0.1", port=5432, dbname="workforce_intelligence_scratch",
                         user="postgres", password=password) as conn, conn.cursor() as cur:
        cur.execute("SET ROLE wi_report_reader")
        for name, columns in VIEWS.items():
            query = f"COPY (SELECT {columns} FROM wi_report.vw_{name} ORDER BY 1, 2, 3) TO STDOUT WITH CSV HEADER"
            with cur.copy(query) as copy:
                data = b"".join(bytes(chunk) for chunk in copy)
            (out / f"{name}.csv").write_bytes(data)
            print(f"{name}: {data.count(b'\n') - 1} rows")


if __name__ == "__main__":
    main()
