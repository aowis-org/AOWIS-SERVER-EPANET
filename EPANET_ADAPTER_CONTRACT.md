# EPANET Adapter Contract

This document defines how the solver-neutral AOWIS hydraulic model is translated to EPANET 2.3 and how native results are represented by the public adapter API.

## API ownership

Shared hydraulic entities, options, results, statuses, and diagnostics remain backend-neutral. EPANET-specific names are used only for the backend entry points and implementation types that directly own or operate on native EPANET state.

Public backend types:

- `EpanetRunner` and `EpanetSimulationManager` select the EPANET backend.
- `EpanetRunRequest`, `EpanetResultRun`, `EpanetQualityResult`, and `EpanetRunState` describe EPANET run orchestration around solver-neutral result timelines.
- `EpanetResultImport` describes INP-to-model import results, including structured diagnostics and whether every detected source feature was represented.
- `EpanetResolvers` converts supported AOWIS input forms into values required by EPANET.

Internal types such as `EpanetProject`, builders, configurators, solvers, result readers, index registries, and report collectors may expose native concepts because they are confined to the adapter implementation. Native `EN_*` calls, constants, indices, error codes, and messages do not become shared model concepts.

## Native project configuration

Every project uses `EN_CMH` flow units and `EN_METERS` pressure units. Values are passed in the canonical units encoded by the AOWIS field names:

| Quantity | Adapter unit |
|---|---|
| Flow, demand, leakage, flow-change limit | m³/h |
| Elevation, head, pressure head, water level, length | m |
| Pipe diameter and Darcy-Weisbach roughness | mm |
| Tank volume | m³ |
| Velocity | m/s |
| Time | s |
| Pump power | kW |
| Energy intensity | kWh/m³ |
| Efficiency and source trace | % |
| Chemical concentration | mg/L |
| Chemical source mass flow | mg/min |
| Water age | h |
| Geographic coordinates | WGS84 degrees |

Hazen-Williams and Chezy-Manning roughness values are dimensionless. Curve point units are determined by the typed curve model. `HydraulicCurveGeneric` preserves backend-defined numeric curve data and therefore has no implied AOWIS measurement unit.

No presentation-unit conversion is performed by the adapter. Currency values use `PumpEnergyOptions::currency_iso4217`; EPANET receives numeric prices and charges but performs no currency conversion.

## Hydraulic translation

The selected headloss formula determines which pipe roughness field is written:

- Hazen-Williams: `roughness_hazen_williams`.
- Darcy-Weisbach: `roughness_darcy_weisbach_mm`.
- Chezy-Manning: `roughness_chezy_manning`.

The native `EN_HEADLOSS` link result is the total hydraulic-head difference across a link. Pipe results store that value as `head_loss_m` and derive `head_loss_gradient_m_per_km` from pipe length.

Junction emitter coefficients and their pressure exponents represent `Q = C · p^n` in m³/h and metres of pressure head. EPANET supports one emitter exponent for the network, so all enabled non-zero emitters must use the same exponent.

Demand Points remain solver-neutral AOWIS entities and are not emitted as EPANET nodes. Each Demand Point stores a logical network attachment independently from its geographic coordinate. A junction attachment projects 100% of the enabled Demand Point demand to that junction. A pipe attachment stores a normalized position from 0.0 (from-node) to 1.0 (to-node); for EPANET's node-demand representation, demand is distributed between the pipe's two enabled junction endpoints as `1 - position` and `position`. This lightweight projection does not create hidden solver junctions. If the exact attachment location must become an explicit hydraulic state point, it should be converted to a real junction in the editable AOWIS model. Disabled Demand Points contribute nothing. The editable source network is not mutated, and Demand Point identity, coordinates, and meter/device data are not emitted to EPANET.

FAVAD leakage uses `leak_area_mm2_per_100m` and `leak_area_expansion_per_pressure_head_mm2_per_m`. These values map directly to `EN_LEAK_AREA` and `EN_LEAK_EXPAN`. The adapter returns pipe leakage, junction-attributed leakage, leakage loss, and the leakage contribution to flow balance.

Pumps support constant power, typed head curves, speed and speed patterns, efficiency configuration, and energy pricing. EPANET has no pump-specific constant-efficiency scalar, so the adapter represents that input with a private one-point efficiency curve. A pump-specific price of zero cannot be distinguished from inheritance in EPANET and is rejected as an unrepresentable override.

The adapter supports PRV, PSV, PBV, FCV, TCV, GPV, and PCV valves. Their settings retain their physical meaning:

- PRV, PSV, and PBV: pressure head in metres.
- FCV: flow in m³/h.
- TCV: dimensionless loss coefficient.
- PCV: percentage open.
- GPV: typed headloss-curve reference.

Simple-control and rule values use quantity-specific model fields. The bundled EPANET 2.3 rule parser exposes `EN_R_POWER` but cannot execute pump-power premises, so the adapter rejects that premise explicitly. Other supported controls and rules are translated to the native Toolkit.

## Water-quality translation

Each requested quality analysis is configured independently after hydraulics have completed and been saved. Supported analyses are chemical concentration, water age, and source trace.

The adapter maps:

- quantity-specific initial node values;
- concentration, mass-booster, flow-paced, and setpoint sources;
- optional source patterns;
- trace-node selection;
- complete-mix, two-compartment, FIFO, and LIFO tank mixing;
- mode-specific tolerance, relative diffusivity, and quality timestep;
- network reaction orders and coefficients;
- independent per-pipe bulk and wall reaction overrides, plus per-tank bulk reaction overrides;
- limiting concentration and roughness correlation.

Chemical sources are applied only during chemical analyses. Source-trace analysis requires an enabled trace node.

EPANET reaction orders are network-wide. Enabled entity overrides must therefore use the applicable network order. Bulk and tank orders may be negative for EPANET's Michaelis-Menten kinetics; wall reaction order must be 0 or 1. Because the Toolkit does not provide setters for every INP-level global reaction directive, the adapter writes effective reaction coefficients to individual pipes and tanks. The applicable per-entity override takes precedence independently for each reaction family. Roughness-correlated coefficients use EPANET's formula for the selected headloss model.

## Execution and result timelines

One `EpanetRunRequest` performs exactly one hydraulic analysis. Its ordered `quality_runs` list may be empty or contain any number of quality analyses. The hydraulic solution is saved once and reused by every quality child.

Water-quality analysis selection is execution state. `NetworkHydraulicDistribution` stores the network's quality inputs and reaction data, while each `WaterQualitySolverOptions` entry in `EpanetRunRequest::quality_runs` supplies the active analysis mode, chemical name, trace node, tolerance, and diffusivity for one child run. The adapter does not mutate the prepared network between quality children.

Hydraulic and quality results use separate timelines because their timesteps and event boundaries can differ. Quality execution uses `EN_stepQ`, so every configured quality timestep is represented rather than only hydraulic event times.

Each quality timeline contains its analysis mode, status, validity, diagnostics, simulation start, and timestep results. Analysis `None` produces a `NotRun` timeline. A failed or cancelled quality child does not invalidate completed hydraulics. Cancellation preserves samples already returned by the active solver lifecycle.

Every executed hydraulic or quality result retains the complete textual report emitted through EPANET's native report callback, including the native EPANET banner, analysis messages, warnings, and formatted result tables. `EpanetResultRun::report_lines` contains the hydraulic report, while each `EpanetQualityResult::report_lines` contains that quality child's independent, self-contained report. Each quality child's `report_text` remains the newline-joined native report. The run-level `report_text` is the directly displayable combined report: it retains the native EPANET banner once, removes repeated child banners, and adds `=== Hydraulics ===` plus analysis-specific water-quality headings. Chemical headings include the chemical name and source-trace headings include the origin node ID, so every report body remains attributable to its request. A rejected, skipped, or cancelled quality child receives a textual status under its heading even when EPANET produced no child report body.

## Enabled entities and references

The prepared simulation snapshot contains enabled nodes and links only. Disabled entities remain in the editable AOWIS model but are absent from the native project and simulation results.

Controls and rules remain in the snapshot so their membership is preserved; their enabled flags determine whether EPANET may execute them. References from enabled entities, controls, or rules to missing or disabled entities are rejected. Report selections silently discard disabled entities but reject unresolved enabled references.

## INP import

`EpanetRunner::importInp()` opens a native EPANET input file and reconstructs supported source data into an `EpanetRunRequest`. Export preserves demand-category values and explicit empty category names from the canonical model rather than accepting `EN_saveinpfile()`'s generated names/limited demand precision. An internal constant factor-1 demand pattern is created only when an explicitly constant demand must be shielded from an active project default pattern; projects with no default demand pattern export constant demands without a synthetic pattern. The supported import surface includes project/global settings, time patterns, all native curve families, junctions, reservoirs, tanks, pipes, pumps, all EPANET valve families, simple controls, structured rules, and the active water-quality analysis configuration plus initial chemical/water-age node state. After `EN_open`, the importer normalizes the live native project with `EN_setflowunits(..., EN_CMH)` and `EN_setoption(..., EN_PRESS_UNITS, EN_METERS)`. Hydraulic inputs are then read back directly through the Toolkit in the canonical units encoded by AOWIS field names, while native pattern, curve, node, and link indices are resolved into AOWIS UUID references.

Imported time patterns and typed curves receive AOWIS UUIDs before entity reconstruction. Constant-power pumps are canonicalized to kW; for US-source projects this uses EPANET's own hp-to-kW factor because the native live-project unit switch does not rewrite constant-power pump values. Junction demands, reservoir heads, tank volume curves, pump head/efficiency curves, pump speed/energy patterns, GPV head-loss curves, PCV characteristic curves, and global/default pattern options are resolved directly to those UUIDs. EPANET default demand-pattern semantics are made explicit on imported demand categories so rebuilding the network preserves the source behavior.


Water-quality import maps `NONE` to no quality child and reconstructs `CHEMICAL`, `AGE`, and `TRACE` into one `WaterQualitySolverOptions` child. Chemical name, mode-specific tolerance, relative diffusivity, quality timestep, and UUID-resolved trace source are retained. Documented EPANET `mg/L` and `ug/L` chemical representations are accepted; `ug/L` initial concentrations and tolerance are converted to canonical AOWIS `mg/L`. Initial chemical concentration and water age are reconstructed for junctions, reservoirs, and tanks. CHEMICAL imports also reconstruct CONCEN, MASS, FLOWPACED, and SETPOINT node sources plus UUID-resolved source patterns. Concentration-style source strengths are canonicalized to `mg/L`; MASS source strengths are canonicalized to `mg/min`. Tank mixing imports complete-mix, two-compartment, FIFO, and LIFO plus the two-compartment fraction. CHEMICAL import reconstructs bulk/wall/tank reaction orders and coefficients, limiting concentration, roughness/reaction correlation, independent pipe bulk/wall overrides, and tank bulk overrides. Reaction coefficients are rescaled with the concentration basis when `ug/L` source data is canonicalized to `mg/L`; wall reaction coefficients are additionally converted from the source EPANET length/area basis to the canonical metre basis, so US-unit first-order `ft/day` coefficients become `m/day` and zero-order square-foot area semantics become square-metre semantics. EPANET negative bulk/tank order is retained as its Michaelis-Menten kinetic mode, while wall order remains restricted to 0 or 1. The quality-import contract is closed by native-vs-imported timeline proof for CHEMICAL, AGE, TRACE, all source types, all tank mixing models, reaction overrides, concentration-basis conversion, and the upstream Net1 chemical model. Successful valid quality imports must not report any deferred quality diagnostic; remaining import incompleteness belongs to non-quality fidelity layers.

Simple controls are reconstructed from `EN_getcontrol()` / `EN_getcontrolenabled()` into quantity-specific AOWIS trigger/action fields and receive deterministic import-local IDs (`CONTROL_<native index>`). Structured rules are reconstructed through the native rule summary, premise, THEN/ELSE action, priority, and enabled-state APIs; referenced nodes and links are resolved to UUIDs. The importer canonicalizes EPANET's parser-level operator synonyms to their semantic comparison operators and reconstructs the leading rule premise as `IF` from premise position because EPANET stores that first premise internally with its AND logical code.

Valid EPANET 2.3 semantics that expose a missing AOWIS representation are adapter/model coverage defects to close; the importer must not permanently discard them merely because the current model is narrower. Import success and completeness are separate. A successful status means the file was opened and all fields claimed by the importer were read successfully. `complete == false` means additional native source content was detected but not represented, and structured warning diagnostics identify those omissions. Simple controls preserve the source distinction between OPEN/CLOSED actions and numeric settings. Reservoir-triggered level controls are represented directly. GPV OPEN/CLOSED actions are recovered from the source `[CONTROLS]` statement because `EN_getcontrol()` returns the GPV curve index instead of its stored OPEN/CLOSED status. Native rule constructs are required to be executable through the bundled EPANET rule engine; defensive rejection remains for Toolkit enum combinations that the EPANET INP parser/runtime itself does not support. Native open/read failures retain the EPANET error code, operation, and message.

The completeness contract is additionally exercised as an end-to-end round trip against the official EPANET Net1, Net2, and Net3 examples and selected upstream test-data networks. For each source, the proof compares native counts for nodes by type, links by type, patterns, curves, simple controls, rules, demand categories, and link vertices against the imported AOWIS model; compares the source-native hydraulic and active quality timelines against the imported request; exports the request to INP; reopens that generated file through native EPANET; and repeats the structural and numerical comparisons after re-import. A source that requires an unrepresentable semantic must therefore surface as `complete == false` instead of passing the proof through silent loss.

## Geometry and export

Node coordinates, link vertices, map labels, and backdrop bounds use the model's WGS84 coordinate fields. INP import therefore converts EPANET drawing geometry at the adapter boundary while `EpanetResultImport::source_geometry` retains the original map units, explicit EPSG code/name, and source node/link/label/backdrop coordinates. An explicit positive CRS token on `[BACKDROP] UNITS`, for example `UNITS feet 3089`, is treated as an EPSG code and takes precedence over the textual unit token. Supported projected CRS values are transformed to WGS84; unsupported EPSG codes are retained, diagnosed, and use the Null Island fallback without projection guessing. Source `DEGREES` geometry without an explicit CRS is treated as geographic and interpreted directly as WGS84 when the values are valid, while retaining that the source datum was unspecified. `METERS` geometry without a CRS is centered at WGS84 0°,0° with metric offsets preserved; `FEET` is first converted to metres; `NONE`, missing units, unsupported CRS fallback, or invalid degree ranges use the explicit synthetic convention of one source map unit = one metre. GeographicLib performs both supported projected-coordinate conversion and the synthetic local-metre to WGS84 conversion. All link vertices, labels, backdrop bounds, and backdrop offsets use the same transform. Nodes with no source `[COORDINATES]` entry receive a deterministic schematic WGS84 layout near the applicable origin. Exported `[COORDINATES]`, `[VERTICES]`, `[LABELS]` and `[BACKDROP]` sections continue to use geographic degrees.

Map labels are MODEL map annotations (MODEL A3 removed the hydraulic `HydraulicMapLabel` collection). They travel next to the network in `EpanetRunRequest::map_annotations`: `importInp()` turns each `[LABELS]` row into a `MapAnnotation` with a new UUIDv7 (blank labels are skipped, labels over 4096 characters are shortened, both with a diagnostic), and an anchor node becomes a typed anchor (`HydraulicNodeJunction`/`Reservoir`/`Tank`) with a signed east/north offset in metres, computed as a WGS84 geodesic (GeographicLib `Geodesic::Inverse`) from the node to the label, so the label keeps its exact position. `retrieveInp()` validates the annotations (MODEL validation, unique UUIDs, every anchor resolves to an entity of the declared type) and writes each one at its displayed position: anchor position plus offset (`Geodesic::Direct` along azimuth `atan2(east, north)`), or `position_wgs84` when free. The anchor node is named only when it is part of the exported network; quotes in the text become apostrophes and line breaks become spaces. Text size, background, monitor visibility, master map visibility and terrain-relative 3D annotation height have no INP representation. EPANET supports node anchors only; AOWIS link anchors and their geographic polyline fraction have no INP anchor representation. The current adapter rejects link-anchored annotations during INP export rather than silently discarding their attachment. `run()` ignores annotations.

INP metadata/report import reconstructs all three title lines, node/link comments and tags, report page/status/summary/messages/energy settings, node/link report selections, field enablement and precision, and physical-field BELOW/ABOVE limits. Report limits are converted from the source EPANET display units into the canonical AOWIS field units. Generic STATE and REACTION/QUALITY thresholds and the backend report `FILE` destination are retained through `HydraulicSimulationReportOptions::backend_commands`. `SETTING BELOW/ABOVE` is only replayable without loss when the source already uses CMH flow and metre pressure units; otherwise import remains successful but explicitly incomplete because a single EPANET setting filter spans link types with incompatible setting units. This is intentionally not expanded into misleading shared-model state. EPANET also has an internal link-quality report field, but its INP parser exposes the same `QUALITY` keyword for node and link quality and resolves that keyword to the node field first, so an INP file cannot independently configure link-quality reporting; AOWIS does not invent a separate import semantic that the source format itself cannot express.

INP export preserves supported project titles, comments, tags, patterns, curves, report options, coordinates, vertices, labels, and backdrop metadata. Generic curves are retained for backend fidelity even when no typed AOWIS entity references them. `retrieveInp()` accepts an `EpanetRunRequest`; because one INP file can encode only one active quality analysis, export accepts zero or one quality child and rejects requests containing more than one.

## Diagnostics

Native failures are represented by `HydraulicSimulationStatus` and `HydraulicSimulationDiagnostic`:

- `backend_name` is `EPANET`.
- `backend_error_code` stores the native numeric error code.
- `backend_operation` stores the native call, such as `EN_runH`.
- `message_backend` stores the native message.
- `stage`, `operation`, `property`, `entity`, `message`, and `details` remain backend-neutral AOWIS fields.

Validation collects independent input problems where continued inspection is safe, allowing callers to highlight multiple invalid entities from one request.

## Public scope limits

The adapter's public contract includes model-to-EPANET simulation, INP import, and INP export. It does not expose:

- mutation of an already-open native project through Toolkit CRUD calls;
- direct project-handle access;
- native pattern-file or hydraulic-file management;
- the binary Output API as a public interface;
- `EN_runproject` as an alternate execution path.

These native APIs remain available inside the bundled EPANET dependency but are not part of `EpanetRunner`.
