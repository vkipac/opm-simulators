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

#ifndef OPM_FLUX_BOUNDARY_HPP
#define OPM_FLUX_BOUNDARY_HPP

#include <opm/input/eclipse/EclipseState/Grid/FaceDir.hpp>
#include <opm/io/eclipse/FluxFile.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <filesystem>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace Opm {

class FluxBoundary
{
public:
    struct Face {
        int interiorActiveCell = -1;
        int interiorLocalCell = -1;
        int interiorGlobalCell = -1;
        int exteriorGlobalCell = -1;
        FaceDir::DirEnum direction = FaceDir::Unknown;
        bool isNnc = false;
        double transmissibility = 0.0;

        //! \brief PVT region of the cell on the far side, as recorded by the
        //!        producing run.
        int exteriorPvtRegion = 0;

        //! \brief Depth of the centre of the cell on the far side.
        //!
        //! \details NaN if the producing run did not record it, in which case
        //!   the recorded pressure has to be taken at face value.
        double exteriorDepth = std::numeric_limits<double>::quiet_NaN();

        //! \brief Equilibration region of the cell on the far side, zero-based.
        //!
        //! \details Needed to find the threshold pressure across the face:
        //!   the sector's own EQLNUM stops at its edge, so it cannot tell what
        //!   region lies beyond. Negative if the producing run did not record
        //!   it, in which case no threshold can be applied.
        int exteriorEquilRegion = -1;

        //! \brief Parent's thermal transmissibility across the face, both
        //!        half-cells in series; zero if not recorded.
        double thermalTransmissibility = 0.0;

        bool operator==(const Face& other) const = default;
    };

    static std::vector<int> buildLocalToActive(const std::vector<int>& localToGlobal);

    static FluxBoundary fromData(const EclIO::FluxFile::Data& data,
                                 const std::vector<int>& localToActive);

    static FluxBoundary load(const std::string& filename,
                             const std::vector<int>& localToActive);

    static std::filesystem::path selectInputPath(const std::filesystem::path& inputDir,
                                                 const std::string& baseName);

    static const EclIO::FluxFile::ReportStep* selectReportStep(const EclIO::FluxFile::Data& data,
                                                                int episodeIndex);

    /// Select the boundary record covering \p time, in seconds.
    ///
    /// Records cover consecutive intervals \c [startTime, startTime+stepLength],
    /// so this works whether the producer wrote one record per time step or one
    /// per report step. Queries outside the recorded range clamp to the first or
    /// the last record.
    ///
    /// Returns nullptr only when there are no records at all.
    static const EclIO::FluxFile::ReportStep* selectRecordAt(const EclIO::FluxFile::Data& data,
                                                              double time);

    std::array<std::vector<int>, 6> buildDirectionalFaceIndices(std::size_t numActiveCells) const;

    /// Boundary faces that reach their neighbour through a non-neighbour
    /// connection, indexed by the interior cell they belong to.
    ///
    /// These cannot go in the directional index: they have no face direction,
    /// because the cell they connect to is not an axis neighbour, and one cell
    /// may carry several of them. The reduced run has no such connection in its
    /// own grid either, so what crosses one enters as a source in the interior
    /// cell rather than through a face.
    std::vector<std::vector<int>> buildNncFaceIndices(std::size_t numActiveCells) const;

    const Face* faceFromSlot(int slot) const;

    //! \brief Replace the default outer-boundary transmissibility of every
    //!        sector face with the one the parent run had across it.
    //!
    //! \param[in] boundaryFaceOrdinal Where a face sits in its cell's list of
    //!   boundary faces, given the interior active cell and the direction. That
    //!   position, not the direction, is how the discretisation addresses a
    //!   boundary face: the stencil appends one per intersection without a
    //!   neighbour, in iteration order, so a cell whose I- neighbour is inside
    //!   the sector carries its I+ face at position zero. Faces it reports as
    //!   absent have no grid face here and are left alone.
    template <class TransmissibilityLike, class BoundaryFaceOrdinal>
    std::size_t applyTransmissibilityOverrides(TransmissibilityLike& transmissibility,
                                               BoundaryFaceOrdinal&& boundaryFaceOrdinal) const
    {
        std::size_t appliedCount = 0;
        for (const auto& face : this->faces_) {
            if (face.isNnc || face.direction == FaceDir::Unknown) {
                continue;
            }
            if (face.interiorActiveCell < 0) {
                continue;
            }
            if (!std::isfinite(face.transmissibility)) {
                continue;
            }

            const auto ordinal = boundaryFaceOrdinal(face.interiorActiveCell, face.direction);
            if (ordinal < 0) {
                continue;
            }

            // A face the parent could not flow through must not become an open
            // boundary here. Zero is applied rather than skipped, because
            // skipping would leave the default outer-boundary value in place
            // and turn a sealing fault, or a MULTREGT of zero, into a leak.
            const auto value = (face.transmissibility > 0.0)
                ? face.transmissibility
                : decltype(face.transmissibility){0};

            transmissibility.setTransmissibilityBoundary(static_cast<unsigned>(face.interiorActiveCell),
                                                         static_cast<unsigned>(ordinal),
                                                         value);
            ++appliedCount;
        }

        return appliedCount;
    }

    //! \brief The side of the interior cell a face lies on: its direction, or
    //!        for a non-neighbour connection the direction towards the exterior
    //!        cell in the parent grid. Lateral before vertical, since an NNC
    //!        that changes column and layer is across a fault; Unknown if the
    //!        two cells are the same.
    FaceDir::DirEnum side(const Face& face) const
    {
        if (!face.isNnc) {
            return face.direction;
        }
        const int nx = this->data_.header.parentNx;
        const int ny = this->data_.header.parentNy;
        if ((nx <= 0) || (ny <= 0) || (face.interiorGlobalCell < 0) || (face.exteriorGlobalCell < 0)) {
            return FaceDir::Unknown;
        }
        const auto ijk = [nx, ny](const int cell)
        { return std::array<int, 3>{cell % nx, (cell / nx) % ny, cell / (nx * ny)}; };
        const auto in = ijk(face.interiorGlobalCell);
        const auto ex = ijk(face.exteriorGlobalCell);
        const int di = ex[0] - in[0];
        const int dj = ex[1] - in[1];
        const int dk = ex[2] - in[2];
        if ((di != 0) && (std::abs(di) >= std::abs(dj))) {
            return (di > 0) ? FaceDir::XPlus : FaceDir::XMinus;
        }
        if (dj != 0) {
            return (dj > 0) ? FaceDir::YPlus : FaceDir::YMinus;
        }
        if (dk != 0) {
            return (dk > 0) ? FaceDir::ZPlus : FaceDir::ZMinus;
        }
        return FaceDir::Unknown;
    }

    //! \brief Give a thermal transmissibility to every face when the file has
    //!        none (FLXTHTR): FLUX files from a DUMPFLUX parent without
    //!        energy, from make_flux --no-parent-grid, or older ones. The
    //!        writer records the array whenever any face
    //!        has one, so a file holding it means its zeros, for a face whose
    //!        cells do not touch, say across a fault with throw.
    //!
    //! \details Each side of a boundary cell has one face in this run's grid,
    //!   and the faces the file records on that side, ordinary ones and
    //!   non-neighbour connections alike, share it in proportion to their flow
    //!   transmissibilities (equally if those are all zero): across a fault
    //!   thrown a full layer the connection to the cell the side actually
    //!   touches takes it all, and the Cartesian neighbour it does not touch
    //!   none. The exterior half-cell is taken as the mirror image of the
    //!   boundary cell, so in series with it a side gets half the cell's own
    //!   boundary half-cell value. Without this, conduction would run over the
    //!   interior half-cell alone, twice the parent's for equal cells, and not
    //!   at all across non-neighbour connections. Returns the number of faces
    //!   filled.
    template <class TransmissibilityLike, class BoundaryFaceOrdinal>
    std::size_t fillMissingThermalTransmissibilities(const TransmissibilityLike& transmissibility,
                                                     BoundaryFaceOrdinal&& boundaryFaceOrdinal)
    {
        // Every rank holds the whole list, so all reach the same verdict.
        if (std::any_of(this->faces_.begin(), this->faces_.end(),
                        [](const Face& face) { return face.thermalTransmissibility > 0.0; })) {
            return 0;
        }

        // Flow transmissibility and number of faces on each side of each cell.
        std::map<std::pair<int, FaceDir::DirEnum>, std::pair<double, int>> sides;
        for (const auto& face : this->faces_) {
            const auto dir = this->side(face);
            if ((face.interiorActiveCell >= 0) && (dir != FaceDir::Unknown)) {
                auto& total = sides[{face.interiorActiveCell, dir}];
                total.first += std::max(face.transmissibility, 0.0);
                ++total.second;
            }
        }

        std::size_t filledCount = 0;
        for (auto& face : this->faces_) {
            const auto dir = this->side(face);
            if ((face.interiorActiveCell < 0) || (dir == FaceDir::Unknown)) {
                continue;
            }
            const auto ordinal = boundaryFaceOrdinal(face.interiorActiveCell, dir);
            if (ordinal < 0) {
                continue;
            }
            const double own = transmissibility.thermalHalfTransBoundary(
                static_cast<unsigned>(face.interiorActiveCell), static_cast<unsigned>(ordinal));
            const auto& total = sides.at({face.interiorActiveCell, dir});
            const double share = (total.first > 0.0)
                ? std::max(face.transmissibility, 0.0) / total.first
                : 1.0 / total.second;
            face.thermalTransmissibility = 0.5 * own * share;
            filledCount += (face.thermalTransmissibility > 0.0);
        }
        return filledCount;
    }

    //! \brief Replace the boundary thermal half transmissibility of every
    //!        recorded face with the parent's, both half-cells in series: the
    //!        temperature imposed at the face is the exterior cell's. Where the
    //!        file records the array, a zero is the parent's too, for cells that
    //!        do not touch, and is imposed like any other value.
    template <class TransmissibilityLike, class BoundaryFaceOrdinal>
    std::size_t applyThermalTransmissibilityOverrides(TransmissibilityLike& transmissibility,
                                                      BoundaryFaceOrdinal&& boundaryFaceOrdinal) const
    {
        if (std::none_of(this->faces_.begin(), this->faces_.end(),
                         [](const Face& face) { return face.thermalTransmissibility > 0.0; })) {
            return 0;
        }

        std::size_t appliedCount = 0;
        for (const auto& face : this->faces_) {
            if (face.isNnc || face.direction == FaceDir::Unknown || face.interiorActiveCell < 0) {
                continue;
            }
            const auto ordinal = boundaryFaceOrdinal(face.interiorActiveCell, face.direction);
            if (ordinal < 0) {
                continue;
            }
            transmissibility.setThermalHalfTransBoundary(static_cast<unsigned>(face.interiorActiveCell),
                                                         static_cast<unsigned>(ordinal),
                                                         face.thermalTransmissibility);
            ++appliedCount;
        }
        return appliedCount;
    }

    const EclIO::FluxFile::Data& data() const;
    const std::vector<Face>& faces() const;

private:
    EclIO::FluxFile::Data data_;
    std::vector<Face> faces_;
};

} // namespace Opm

#endif // OPM_FLUX_BOUNDARY_HPP
