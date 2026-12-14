/*
  Copyright 2026 Equinor ASA

  This file is part of the Open Porous Media project (OPM).

  OPM is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  OPM is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with OPM.  If not, see <http://www.gnu.org/licenses/>.
*/

#ifndef OPM_FLUX_ACTIVATION_HPP
#define OPM_FLUX_ACTIVATION_HPP

#include <string>
#include <vector>

namespace Opm {

class EclipseState;

bool applyUseFluxActnum(EclipseState& eclipseState);

/// Keep these keywords' values for every Cartesian cell when USEFLUX narrows
/// ACTNUM, for models that still need the cells outside the sector.
void retainBeforeUseFlux(const std::vector<std::string>& keywords);

/// A kept keyword by Cartesian index, or nullptr when it was not kept.
const std::vector<double>* retainedBeforeUseFlux(const std::string& keyword);

/// The deck's ACTNUM by Cartesian index before USEFLUX narrowed it, or nullptr
/// when USEFLUX did not apply.
const std::vector<int>* actnumBeforeUseFlux();

} // namespace Opm

#endif // OPM_FLUX_ACTIVATION_HPP
