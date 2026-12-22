version 18.0
set more off
set rng mt64
args input output repetitions

if `"`input'"' == "" {
    local workbooks : dir "." files "*.xlsx"
    local count : word count `workbooks'
    if `count' != 1 {
        display as error "Specify the input workbook as the first argument."
        exit 198
    }
    local input : word 1 of `workbooks'
}
if `"`output'"' == "" {
    local path = subinstr(`"`input'"', char(92), "/", .)
    local output = substr(`"`path'"', 1, strrpos(`"`path'"', "/")) + "blue_bay_results.docx"
}
if "`repetitions'" == "" local repetitions 1000
confirm integer number `repetitions'
assert `repetitions' >= 2

if fileexists("D:/stata/ado/command/p/pystacked.ado") sysdir set SITE "D:/stata/ado/command"
if fileexists("D:/stata/ado/plus/i/ivreg2.ado") sysdir set PLUS "D:/stata/ado/plus"
local archive "E:/WEB/codex/2026-10-27/stata/outputs"
capture local folders : dir "`archive'" dirs "POC_Lasso*"
foreach folder of local folders {
    if fileexists(`"`archive'/`folder'/pystacked.py"') quietly adopath ++ `"`archive'/`folder'"'
}
capture findfile pystacked.py
if _rc & fileexists("D:/stata/ado/command/py/pystacked.py") quietly adopath ++ "D:/stata/ado/command/py"
findfile pystacked.py
local stacked_script `"`r(fn)'"'
if fileexists("E:/python-ddml/python.exe") capture set python_exec "E:/python-ddml/python.exe"
python: import sys; from pathlib import Path; from sfi import Macro
python: sys.path[:0] = [str(Path(Macro.getLocal("stacked_script")).parent), "D:/stata/ado/command/py"]

import excel using `"`input'"', firstrow clear
isid ID year
local x GDP pop_density night_light pm25 dust sec_industry_share haiba temp precip wind_speed ///
    ctrl_primary_industry_share ctrl_above_scale_industrial_firm

capture program drop bb_dml
program define bb_dml, rclass
    syntax [if], OUTcome(varname) Dvar(varname) CONTrols(varlist) ///
        [METHOD(string) FOLDS(integer 5) FOLDvar(varname)]
    if "`method'" == "" local method lassocv
    marksample touse
    markout `touse' `outcome' `dvar' `controls' `foldvar' ID year
    sort ID year
    local predictors `controls' i.ID i.year
    local folds_option kfolds(`folds')
    local variance robust
    if "`foldvar'" != "" {
        local predictors `controls'
        local folds_option foldvar(`foldvar')
        local variance vce(ols)
    }
    set seed 42
    quietly ddml init partial if `touse', mname(bb_model) `folds_option'
    quietly ddml E[D|X], mname(bb_model) learner(bb_dfit): pystacked `dvar' `predictors', type(reg) method(`method') njobs(1)
    quietly ddml E[Y|X], mname(bb_model) learner(bb_yfit): pystacked `outcome' `predictors', type(reg) method(`method') njobs(1)
    quietly ddml crossfit, mname(bb_model)
    quietly ddml estimate, mname(bb_model) `variance'
    tempname row
    matrix `row' = (_b[`dvar'], _se[`dvar'], 2*normal(-abs(_b[`dvar']/_se[`dvar'])), e(N))
    quietly ddml drop, mname(bb_model)
    return matrix row = `row'
end

capture program drop bb_iv
program define bb_iv, rclass
    syntax, CONTrols(varlist) INSTRuments(varlist min=2 max=2)
    local length : word 1 of `instruments'
    local distance : word 2 of `instruments'
    quietly ivreg2 poc20 `controls' i.ID i.year (policy_it = `instruments'), robust partial(i.ID i.year)
    assert e(jdf) == 1
    tempvar sample
    quietly generate byte `sample' = e(sample)
    tempname result
    local n = e(N)
    local p = 2*normal(-abs(_b[policy_it]/_se[policy_it]))
    matrix `result' = (_b[policy_it] \ _se[policy_it] \ `p' \ `n' \ e(idstat) \ e(idp) \ e(widstat) \ e(jp))
    quietly regress policy_it `instruments' `controls' i.ID i.year if `sample', vce(robust)
    assert e(N) == `n'
    local p_length = 2*ttail(e(df_r), abs(_b[`length']/_se[`length']))
    local p_distance = 2*ttail(e(df_r), abs(_b[`distance']/_se[`distance']))
    matrix `result' = (_b[`length'] \ _se[`length'] \ `p_length' \ _b[`distance'] \ _se[`distance'] \ `p_distance' \ `result')
    return matrix column = `result'
end

capture program drop bb_heterogeneity
program define bb_heterogeneity, rclass
    syntax, GROUP(varname) FOLD(varname) CONTrols(varlist)
    tempvar sample interaction
    mark `sample'
    markout `sample' poc20 policy_it `group' `fold' `controls' ID year
    quietly generate double `interaction' = policy_it * `group'
    foreach variable in poc20 `interaction' policy_it `controls' {
        tempvar residual
        quietly areg `variable' i.year if `sample', absorb(ID)
        quietly predict double `residual' if e(sample), residuals
        local within `within' `residual'
    }
    gettoken y within : within
    gettoken d within : within
    bb_dml if `sample', outcome(`y') dvar(`d') controls(`within') foldvar(`fold')
    return add
end

capture program drop bb_table
program define bb_table
    syntax name(name=values), TAB(name) TITLE(string) ROWS(string) [HEADERS(string) FORMAT(string)]
    local regression = `"`headers'"' == ""
    if `regression' local headers `""Model" "Coefficient" "SE" "p value" "N""'
    if "`format'" == "" local format %11.4f
    putdocx paragraph, style(Heading2)
    putdocx text ("`title'")
    putdocx table `tab' = matrix(`values'), rownames colnames nformat(`format') border(all, nil) headerrow(1)
    local j = 0
    foreach heading of local headers {
        local ++j
        putdocx table `tab'(1,`j') = ("`heading'")
    }
    local i = 1
    foreach label of local rows {
        local ++i
        putdocx table `tab'(`i',1) = ("`label'")
    }
    assert `i' == rowsof(`values') + 1 & `j' == colsof(`values') + 1
    putdocx table `tab'(.,2/`j'), halign(center)
    putdocx table `tab'(1,.), bold border(top, single) border(bottom, single)
    putdocx table `tab'(`i',.), border(bottom, single)
    if `regression' {
        putdocx table `tab'(.,4), nformat(%9.4g)
        putdocx table `tab'(.,5), nformat(%9.0f)
    }
end

tempname desc base iv sample_tests specs mech hetero
tempvar ln_so2
quietly generate double `ln_so2' = ln(SO2) if SO2 > 0
foreach outcome in poc20 chl_a_mg_m3 GDP pop_density night_light pm25 ctrl_above_scale_industrial_firm ///
    temp precip dust haiba wind_speed sec_industry_share `ln_so2' impervious_desc ter_industry_share green_patent_log {
    quietly summarize `outcome' if !missing(poc20)
    matrix `desc' = (nullmat(`desc') \ (r(N), r(mean), r(sd), r(min), r(max)))
}

display as text "Baseline regressions"
foreach method in lassocv elasticcv ridgecv {
    bb_dml, outcome(poc20) dvar(policy_it) controls(`x') method(`method')
    matrix `base' = (nullmat(`base') \ r(row))
}

display as text "Instrumental variables"
bb_iv, controls(`x') instruments(iv_length iv_distance)
matrix `iv' = r(column)
bb_iv, controls(`x') instruments(iv_length_full iv_distance_full)
matrix `iv' = (`iv', r(column))

display as text "Robustness tests"
foreach cut in 1 5 {
    preserve
    quietly winsor2 poc20 `x', replace cuts(`cut' `=100-`cut'')
    bb_dml, outcome(poc20) dvar(policy_it) controls(`x')
    matrix `sample_tests' = (nullmat(`sample_tests') \ r(row))
    restore
}
preserve
sort ID year
tempvar pscore matched
quietly logit treat `x' if year == 2015
quietly predict double `pscore' if e(sample), pr
set seed 42
quietly psmatch2 treat if year == 2015, pscore(`pscore') neighbor(3) caliper(0.05) common
quietly bysort ID: egen byte `matched' = max(year == 2015 & _support == 1 & ///
    ((_treated == 1 & !missing(_nn) & _nn > 0) | (_treated == 0 & !missing(_weight) & _weight > 0)))
bb_dml if `matched' == 1, outcome(poc20) dvar(policy_it) controls(`x')
matrix `sample_tests' = (`sample_tests' \ r(row))
restore
foreach outcome in poc10 poc40 chl_a_mg_m3 {
    bb_dml if !missing(poc20), outcome(`outcome') dvar(policy_it) controls(`x')
    matrix `sample_tests' = (`sample_tests' \ r(row))
    if "`outcome'" == "poc40" {
        local radius_row = rowsof(`sample_tests')
        assert el(`sample_tests', `radius_row', 4) == el(`base', 1, 4)
    }
}
foreach k in 3 10 {
    bb_dml, outcome(poc20) dvar(policy_it) controls(`x') folds(`k')
    matrix `specs' = (nullmat(`specs') \ r(row))
}
foreach policy in lowcarbon_did inspector_entry {
    bb_dml, outcome(poc20) dvar(policy_it) controls(`x' `policy')
    matrix `specs' = (`specs' \ r(row))
}

display as text "Placebo test"
preserve
tempvar perm_sample
tempfile draws image
tempname observed placebo graph
local figure "`image'.png"
mark `perm_sample'
markout `perm_sample' poc20 policy_it ID year `x'
quietly keep if `perm_sample'
sort ID year
quietly tabulate ID, generate(bb_perm_id_)
drop bb_perm_id_1
unab county_fe : bb_perm_id_*
quietly tabulate year, generate(bb_perm_year_)
drop bb_perm_year_1
unab year_fe : bb_perm_year_*
local predictors `x' `county_fe' `year_fe'

python:
import ast
from concurrent.futures import ThreadPoolExecutor
from math import erfc, sqrt
import warnings

import numpy as np
import pystacked
from sfi import Data, Macro, Matrix
from sklearn.linear_model import ElasticNetCV
from sklearn.model_selection import KFold
from sklearn.preprocessing import StandardScaler
from threadpoolctl import threadpool_limits

original_fit = pystacked.run_stacked
treatment_fits = []

def record_fit(*args, **kwargs):
    if args[3] == "policy_it":
        treatment_fits.append((int(args[11]), args[7], args[8], int(args[21]), bool(args[22])))
    return original_fit(*args, **kwargs)

pystacked.run_stacked = record_fit
end
set seed 42
quietly ddml init partial, mname(bb_perm) kfolds(5)
quietly ddml E[D|X], mname(bb_perm) learner(bb_perm_d): pystacked policy_it `predictors', type(reg) method(lassocv) njobs(1)
quietly ddml E[Y|X], mname(bb_perm) learner(bb_perm_y): pystacked poc20 `predictors', type(reg) method(lassocv) njobs(1)
capture noisily ddml crossfit, mname(bb_perm)
local fit_status = _rc
python: pystacked.run_stacked = original_fit
if `fit_status' exit `fit_status'
quietly ddml estimate, mname(bb_perm) robust
assert e(N) == el(`base', 1, 4)
assert abs(_b[policy_it] - el(`base', 1, 1)) < 1e-7
assert abs(_se[policy_it] - el(`base', 1, 2)) < 1e-7
matrix `observed' = (_b[policy_it], _se[policy_it], e(N))
matrix `placebo' = J(1, 6, .)
sort ID year

python:
def run_placebo():
    fields = "year bb_perm_fid_1 poc20 policy_it bb_perm_y_1 bb_perm_d_1 " + Macro.getLocal("predictors")
    data = np.asarray(Data.get(var=fields.split()), dtype=float)
    year, fold, y, treatment, y_fit, d_fit = data[:, :6].T
    controls = data[:, 6:]
    residual_y = y - y_fit
    residual_y -= residual_y.mean()
    groups = [np.flatnonzero(year == value) for value in np.unique(year)]
    n = len(y)
    inputs = []
    assert len(treatment_fits) == 5
    for k, (seed, options, pipeline, folds, shuffle_cv) in enumerate(treatment_fits, 1):
        assert ast.literal_eval(pipeline) == ("stdscaler",)
        settings = ast.literal_eval(options.replace("'random_state':rng", "'random_state':None"))[0]
        if "'random_state':rng" in options:
            settings["random_state"] = seed
        settings.setdefault("n_jobs", 1)
        train, test = fold != k, fold == k
        scaler = StandardScaler()
        train_x = scaler.fit_transform(controls[train])
        test_x = scaler.transform(controls[test])
        cv = list(KFold(n_splits=folds, shuffle=shuffle_cv, random_state=seed if shuffle_cv else None).split(train_x))
        inputs.append((train, test, train_x, test_x, cv, settings))

    def predict(values):
        prediction = np.empty_like(values)
        for train, test, train_x, test_x, cv, settings in inputs:
            model = ElasticNetCV(cv=cv, **settings).fit(train_x, values[train])
            prediction[test] = model.predict(test_x)
        return prediction

    def effect(values, prediction):
        d = values - prediction
        d -= d.mean()
        ss = d @ d
        b = d @ residual_y / ss
        score = d * (residual_y - b * d)
        se = sqrt((n / (n - 2)) * (score @ score)) / ss
        return b, se, erfc(abs(b / se) / sqrt(2))

    def shuffle(draw):
        rng = np.random.default_rng(20260728 + draw)
        values = np.empty_like(treatment)
        for idx in groups:
            values[idx] = rng.permutation(treatment[idx])
        return effect(values, predict(values))

    repetitions = int(Macro.getLocal("repetitions"))
    with threadpool_limits(limits=1), warnings.catch_warnings():
        warnings.simplefilter("ignore")
        np.testing.assert_allclose(predict(treatment), d_fit, rtol=1e-7, atol=1e-8)
        b, se, _ = effect(treatment, d_fit)
        np.testing.assert_allclose([b, se, n], Matrix.get(Macro.getLocal("observed"))[0], rtol=0, atol=1e-10)
        with ThreadPoolExecutor(max_workers=min(8, repetitions)) as pool:
            draws = np.asarray(list(pool.map(shuffle, range(1, repetitions + 1))))
    coefficients, _, p = draws.T
    mean = coefficients.mean()
    extreme = np.count_nonzero(np.abs(coefficients - mean) >= abs(b - mean))
    np.savetxt(Macro.getLocal("draws"), draws[:, [0, 2]], delimiter=",", header="b,p", comments="")
    Matrix.store(Macro.getLocal("placebo"), [[b, repetitions, mean, coefficients.std(ddof=1),
                                           (1 + extreme) / (1 + repetitions), int(np.count_nonzero(p >= .10))]])

run_placebo()
end
quietly ddml drop, mname(bb_perm)
restore
preserve
quietly import delimited using `"`draws'"', varnames(1) clear
twoway (scatter p b, msize(vsmall) mcolor(navy%40)) (kdensity b, yaxis(2)), ///
    xline(`=el(`placebo',1,1)', lpattern(dash)) yline(.10, lpattern(shortdash)) ///
    xtitle("Simulated coefficient") ytitle("p value", axis(1)) ytitle("Density", axis(2)) ///
    legend(order(1 "Simulated p values" 2 "Kernel density")) name(`graph', replace)
graph export `"`figure'"', as(png) name(`graph') width(1600) replace
graph drop `graph'
restore

display as text "Mechanism tests"
foreach outcome in SO2 impervious_ratio2 ter_pct green_patent_log {
    bb_dml if !missing(poc20), outcome(`outcome') dvar(policy_it) controls(`x')
    matrix `mech' = (nullmat(`mech') \ r(row))
}
display as text "Heterogeneity tests"
foreach group in high_human high_water high_gov {
    local fold fold_common
    if "`group'" == "high_gov" local fold fold_gov
    bb_heterogeneity, group(`group') fold(`fold') controls(`x')
    matrix `hetero' = (nullmat(`hetero') \ r(row))
}

putdocx begin, pagesize(A4) font("Arial", 10)
putdocx paragraph, style(Title)
putdocx text ("Blue Bay Restoration - Replication Results")
bb_table `desc', tab(desc) title("Table 1. Descriptive statistics") headers("Variable N Mean SD Min Max") ///
    rows("POC Chl-a GDP Pop NG PM2.5 Industry Temp Precip Dust Elev Wind Secondary SO2 Impervious Tertiary Patents")
putdocx table desc(.,2), nformat(%9.0f)
bb_table `base', tab(base) title("Table 2. Baseline regressions") rows(`""Lasso CV" "Elastic net CV" "Ridge CV""')
bb_table `iv', tab(iv) title("Table 3. Instrumental variables") format(%12.6g) ///
    headers(`""Statistic" "Manuscript IV sample" "Full IV sample""') ///
    rows(`""Coastline length" "Length SE" "Length p value" "Inverse distance" "Distance SE" "Distance p value" "Policy effect" "Policy SE" "Policy p value" "Observations" "KP rk LM" "KP rk LM p value" "KP rk Wald F" "Hansen J p value""')
putdocx table iv(11,2/3), nformat(%9.0f)
bb_table `sample_tests', tab(sensitivity) title("Table A.1. Sample and outcome checks") ///
    rows(`""1% winsorization" "5% winsorization" "Propensity score matching" "10 km POC" "40 km POC (20 km sample)" "Chlorophyll a""')
putdocx table sensitivity(`=`radius_row'+1',5) = ("")
bb_table `specs', tab(specs) title("Table A.2. Folds and concurrent policies") ///
    rows(`""3 folds" "10 folds" "Low-carbon pilot" "Environmental inspections""')
putdocx paragraph, style(Heading2)
putdocx text ("Figure A.1. Placebo test")
putdocx paragraph, halign(center)
putdocx image `"`figure'"', width(6)
matrix colnames `placebo' = Observed Draws Mean SD Empirical_p Insignificant_draws
putdocx table simulation = matrix(`placebo'), colnames nformat(%9.4g)
putdocx table simulation(2,2), nformat(%9.0f)
putdocx table simulation(2,6), nformat(%9.0f)
bb_table `mech', tab(mech) title("Table 4. Mechanisms") ///
    rows(`""Industrial pollution" "Spatial regulation" "Industrial transition" "Green innovation""')
bb_table `hetero', tab(hetero) title("Table 5. Heterogeneity (ordinary standard errors)") ///
    rows(`""High human activity" "High initial POC" "High local governance spending""')
putdocx save `"`output'"', replace
capture erase `"`figure'"'
