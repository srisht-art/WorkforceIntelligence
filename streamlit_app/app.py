"""Workforce Intelligence dashboard. Reads only the exported, privacy-protected CSV files."""

from pathlib import Path

import altair as alt
import pandas as pd
import streamlit as st

DATA = Path(__file__).parent / "data"
AGE = {"A1": "A1: 18-24", "A2": "A2: 25-34", "A3": "A3: 35-44", "A4": "A4: 45-54", "A5": "A5: 55-60"}
TENURE = {"T1": "T1: 0-1 years", "T2": "T2: 2-5 years", "T3": "T3: 6-10 years", "T4": "T4: 11+ years"}


@st.cache_data
def load(name: str) -> pd.DataFrame:
    return pd.read_csv(DATA / f"{name}.csv").replace({"age_band": AGE, "tenure_band": TENURE})


def choose(df: pd.DataFrame, column: str, label: str) -> pd.DataFrame:
    picked = st.sidebar.multiselect(label, sorted(df[column].unique()))
    return df[df[column].isin(picked)] if picked else df


def bar(df, category, value, title, fmt=",.0f", horizontal=False, color=None):
    st.subheader(title)
    if df.empty:
        st.info("No visible groups for this selection.")
        return
    cat = alt.Y(f"{category}:N", sort="-x", title=None) if horizontal else alt.X(f"{category}:N", title=None)
    num = f"{value}:Q"
    axis = alt.Axis(format=fmt)
    enc = {"y": cat, "x": alt.X(num, title=None, axis=axis)} if horizontal else {"x": cat, "y": alt.Y(num, title=None, axis=axis)}
    if color:
        enc["color"] = alt.Color(f"{color}:N", title=None)
    tips = [category] + ([color] if color else []) + [alt.Tooltip(num, format=fmt)]
    st.altair_chart(alt.Chart(df).mark_bar().encode(tooltip=tips, **enc), width="stretch")


def rates(df: pd.DataFrame, by: str) -> pd.DataFrame:
    g = df.dropna(subset=["attrition_yes_count", "attrition_no_count"]).groupby(by, as_index=False)[
        ["attrition_yes_count", "attrition_no_count"]].sum()
    g["rate"] = g.attrition_yes_count / (g.attrition_yes_count + g.attrition_no_count)
    return g


def weighted(df: pd.DataFrame, by: str, value: str, weight: str) -> pd.DataFrame:
    v = df.dropna(subset=[value, weight])
    g = v.assign(total=v[value] * v[weight]).groupby(by, as_index=False)[["total", weight]].sum()
    g["average"] = g.total / g[weight]
    return g


def table(df: pd.DataFrame, required: str) -> None:
    shown = df.dropna(subset=[required]).rename(columns=lambda c: c.replace("_", " ").capitalize())
    st.dataframe(shown, hide_index=True, width="stretch")


def overview() -> None:
    df = load("workforce_overview")
    for column, label in [("department", "Department"), ("job_level", "Job level"), ("gender", "Gender"), ("age_band", "Age band")]:
        df = choose(df, column, label)
    df = df.dropna(subset=["headcount"])
    st.metric("Visible headcount", f"{df.headcount.sum():,.0f}")
    left, right = st.columns(2)
    with left:
        bar(df.groupby("department", as_index=False).headcount.sum(), "department", "headcount", "By department", horizontal=True)
    with right:
        bar(df.groupby(["age_band", "gender"], as_index=False).headcount.sum(), "age_band", "headcount", "By age and gender", color="gender")
    st.subheader("Department by job level")
    table(df.groupby(["department", "job_level"], as_index=False).headcount.sum(), "headcount")


def attrition() -> None:
    role = load("attrition_by_role").dropna(subset=["attrition_yes_count", "attrition_no_count"])
    leavers, total = role.attrition_yes_count.sum(), (role.attrition_yes_count + role.attrition_no_count).sum()
    st.metric("Attrition rate (visible groups)", f"{leavers / total:.1%}" if total else "n/a")
    left, right = st.columns(2)
    with left:
        bar(rates(role, "job_role"), "job_role", "rate", "By job role", ".1%", horizontal=True)
    with right:
        bar(rates(load("attrition_by_tenure"), "tenure_band"), "tenure_band", "rate", "By tenure", ".1%")
    table(role, "headcount")


def compensation() -> None:
    df = choose(load("compensation_performance"), "department", "Department")
    bar(weighted(df, "job_role", "mean_monthly_income", "eligible_employee_count"), "job_role", "average",
        "Mean monthly income by job role", horizontal=True)
    table(df, "eligible_employee_count")


def tenure() -> None:
    df = choose(load("tenure_career_development"), "department", "Department")
    left, right = st.columns(2)
    for column, by, title, flat in [(left, "job_role", "by job role", True), (right, "tenure_band", "by tenure", False)]:
        with column:
            bar(weighted(df, by, "mean_years_since_last_promotion", "headcount"), by, "average",
                f"Years since promotion {title}", ".1f", horizontal=flat)
    table(df, "headcount")


st.set_page_config(page_title="Workforce Intelligence", layout="wide")
st.title("Workforce Intelligence")
st.caption("Fictional IBM HR sample data. Small or inferable groups are hidden, so figures cover visible groups only.")
if not (DATA / "workforce_overview.csv").exists():
    st.error("Data files are missing. Run export_views.py first.")
    st.stop()
PAGES = {"Workforce Overview": overview, "Attrition": attrition,
         "Compensation & Performance": compensation, "Tenure & Career": tenure}
PAGES[st.sidebar.radio("Page", list(PAGES))]()
