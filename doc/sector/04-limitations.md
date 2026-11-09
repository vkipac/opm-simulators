# Limitations {#limitations}

* **Black-oil models only.** DUMPFLUX and USEFLUX work with the black-oil
  simulators. A compositional run that would write a FLUX file stops with an
  error. Water-borne gas (Rsw) and vaporised water (Rvw), solvent, polymer,
  brine and tracers are not carried across the boundary: the fluid entering
  the sector has no solvent, polymer, salt or tracer. In thermal runs, with
  THERMAL or with the sequential temperature model (TEMP), the boundary
  carries enthalpy and conducts heat, with the exterior temperature and
  thermal transmissibility the parent recorded.

* **Estimated conduction without `FLXTHTR`.** A FLUX file from a DUMPFLUX
  parent without energy, or from make_flux with `--no-parent-grid`, has no
  thermal transmissibilities, and the reduced run estimates them from its
  boundary cells, taking each side of a cell to be wholly in contact with
  the parent cells beyond it. A side that
  carries no flow is taken to be a sealed contact, which conducts in the
  parent, since the file cannot tell it from no contact. The top and bottom
  cells of a block thrown against the boundary, whose sides partly or
  wholly face nothing in the parent, therefore conduct more than they did
  there. make_flux with `--no-parent-grid`, moreover, finds the
  non-neighbour connections in the parent's EGRID, which leaves out those
  sealed to flow; the heat that crosses one of those in the parent goes to
  the cell's Cartesian neighbour instead.

* **One sector per reduced run.** A FLUX file describes one FLUXNUM region,
  and a reduced run covers one region. FLUXREG accepts a list of regions,
  but the boundary data only fits if together they make up the region the
  FLUX file describes.

* **Wells must lie within one region.** A DUMPFLUX run stops if a well has
  connections in more than one FLUXNUM region. A reduced run would only see
  the part of such a well that lies in its sector.

* **No feedback to the outside.** The boundary data is the parent's. Changes
  made inside the sector do not change the state outside it, so a change
  that would have affected the rest of the field, and through it the flow
  back into the sector, is only accounted for by the pressure boundary's
  response to the local pressure difference. The larger the change, the
  further from the boundary it should be.

* **Wells outside the sector follow the parent.** Their rates are the
  parent's, whatever happens inside the sector. Group controls are applied
  to the wells inside the sector with the outside wells' parent rates held
  fixed. ACTIONX conditions and UDQs see the parent's values for everything
  the sector cannot compute; an ACTIONX that would have acted on a well
  outside the sector changes that well in the schedule, but not its rates.
  An action replayed from the parent's triggers happens when it did in the
  parent, whatever changed inside the sector, and only make_flux records
  the triggers: with a DUMPFLUX file every condition is evaluated.

* **Same grid geometry.** A reduced run must use either the parent grid, or
  a grid of the dimensions of the region's bounding box with the same cells.
  Refining or coarsening the sector, or a sector grid that is not the
  bounding box, is not supported.

* **make_flux is limited by the parent's output.** Boundary records exist
  only where the parent wrote a restart, and the boundary is interpolated in
  time between them. Exterior relative permeabilities and capillary
  pressures are evaluated from saturation functions, without hysteresis.
  Flux mode needs FLOWS in the restart files and a mapping rather than a
  FLUXNUM file. Only summary vectors the parent reported can be embedded,
  which in practice means the parent needs FLUXALL.

* **Restarts and local grid refinements.** Restarted runs and models with
  local grid refinements have not been tested with DUMPFLUX or USEFLUX.

* **File size.** A DUMPFLUX file grows with the number of boundary faces and
  time steps. Drogon's 2427 faces over 157 time steps take 34 MB in pressure
  mode. `--flux-boundary-min-interval-between-samples` reduces the number of
  records.
