import json
from pathlib import Path

page_dir = Path(r"C:\Workforce Intelligence\reports\Nexora_Workforce_Intelligence_recovery.Report\definition\pages\13869636d0892c903876")
T = "wi_report vw_workforce_overview"
QT = f"'{T}'"


def col_field(col: str) -> dict:
    return {"Column": {"Expression": {"SourceRef": {"Entity": T}}, "Property": col}}


def meas_field(m: str) -> dict:
    return {"Measure": {"Expression": {"SourceRef": {"Entity": T}}, "Property": m}}


def main() -> None:
    page_json = {
        "$schema": "https://developer.microsoft.com/json-schemas/fabric/item/report/definition/page/2.2.0/schema.json",
        "name": "13869636d0892c903876",
        "displayName": "Workforce Overview",
        "displayOption": "FitToPage",
        "height": 1080,
        "width": 1920,
        "filterConfig": {
            "filters": [{
                "name": "snapshot_id_filter",
                "field": col_field("snapshot_id"),
                "type": "Categorical",
                "howCreated": "User",
                "filter": {
                    "Version": 2,
                    "From": [{"Name": "t", "Entity": T, "Type": 0}],
                    "Where": [{"Condition": {"In": {"Expressions": [{"Column": {"Expression": {"SourceRef": {"Source": "t"}}, "Property": "snapshot_id"}}], "Values": [[{"Literal": {"Value": "8L"}}]]}}}],
                },
            }]
        },
    }
    (page_dir / "page.json").write_text(json.dumps(page_json, indent=2), encoding="utf-8")

    visuals_dir = page_dir / "visuals"
    visuals_dir.mkdir(exist_ok=True)

    def write_visual(vid, tab_order, x, y, w, h, vtype, query_state, title, extra_objects=None):
        vdir = visuals_dir / vid
        vdir.mkdir(exist_ok=True)
        t_lit = f"'{title}'"
        objs = {"title": [{"properties": {"show": {"expr": {"Literal": {"Value": "true"}}}, "text": {"expr": {"Literal": {"Value": t_lit}}}}}]}
        if extra_objects:
            objs.update(extra_objects)
        doc = {
            "$schema": "https://developer.microsoft.com/json-schemas/fabric/item/report/definition/visualContainer/2.7.0/schema.json",
            "name": vid,
            "position": {"x": x, "y": y, "z": 0, "height": h, "width": w, "tabOrder": tab_order},
            "visual": {
                "visualType": vtype,
                "query": {"queryState": query_state},
                "objects": objs,
            },
        }
        (vdir / "visual.json").write_text(json.dumps(doc, indent=2), encoding="utf-8")

    def proj_m(m: str) -> dict:
        return {"field": meas_field(m), "queryRef": f"{QT}.{m}", "nativeQueryRef": m}

    def proj_c(c: str) -> dict:
        return {"field": col_field(c), "queryRef": f"{QT}.{c}", "nativeQueryRef": c}

    write_visual("kpi_headcount", 0, 40, 40, 440, 140, "card", {"Values": {"projections": [proj_m("Visible Headcount Subtotal")]}}, "Visible Headcount Subtotal (Excludes <10)")
    write_visual("kpi_attrition_yes", 1, 500, 40, 440, 140, "card", {"Values": {"projections": [proj_m("Visible Attrition Yes Subtotal")]}}, "Visible Attrition Yes (Excludes <10)")
    write_visual("kpi_attrition_rate", 2, 960, 40, 440, 140, "card", {"Values": {"projections": [proj_m("Visible Attrition Rate (%)")]}}, "Visible Attrition Rate (Unsuppressed Cells)")

    for idx, (vid, col, label) in enumerate([
        ("slicer_department", "department", "Department"),
        ("slicer_job_level", "job_level", "Job Level"),
        ("slicer_gender", "gender", "Gender"),
        ("slicer_age_band", "age_band", "Age Band"),
    ]):
        write_visual(vid, 3 + idx, 1440, 40 + idx * 110, 440, 95, "slicer", {"Data": {"projections": [proj_c(col)]}}, label)

    write_visual("chart_dept_bar", 7, 40, 210, 660, 380, "clusteredBarChart", {
        "Category": {"projections": [proj_c("department")]},
        "Y": {"projections": [proj_m("Visible Headcount Subtotal")]},
    }, "Visible Headcount Subtotal by Department")

    write_visual("chart_age_gender", 8, 740, 210, 660, 380, "stackedColumnChart", {
        "Category": {"projections": [proj_c("age_band")]},
        "Series": {"projections": [proj_c("gender")]},
        "Y": {"projections": [proj_m("Visible Headcount Subtotal")]},
    }, "Visible Headcount Subtotal by Age Band & Gender")

    write_visual("matrix_dept_level", 9, 40, 620, 1360, 420, "pivotTable", {
        "Rows": {"projections": [proj_c("department"), proj_c("job_level")]},
        "Values": {"projections": [proj_m("Visible Headcount Subtotal"), proj_m("Visible Attrition Rate (%)")]},
    }, "Workforce Overview (Department x Job Level)", extra_objects={
        "subTotals": [{"properties": {"rowSubtotals": {"expr": {"Literal": {"Value": "false"}}}, "columnSubtotals": {"expr": {"Literal": {"Value": "false"}}}}}]
    })

    print("GENERATED_OK")


if __name__ == "__main__":
    main()
