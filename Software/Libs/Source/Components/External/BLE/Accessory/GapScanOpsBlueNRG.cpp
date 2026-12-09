/**
 ******************************************************************************
 * @file    GapScanOpsBlueNRG.cpp
 * @brief   BlueNRG-2 implementation of the GAP scan-operations port.
 ******************************************************************************
 */

#define LOG_MODULE_PRX      "BLE.ScanOps"
#define LOG_MODULE_LEVEL    LOG_LEVEL_INFO
#include "Logger.h"

#include "GapScanOpsBlueNRG.hpp"

#include "una_ble.h"

namespace Ble
{

namespace {

// GAP is initialised with controller privacy enabled, so only a resolvable
// private own-address is accepted; public/random are rejected 0x42.
constexpr uint8_t kOwnAddrType = UNA_BLE_RESOLVABLE_PRIVATE_ADDR;

}  // namespace

bool GapScanOpsBlueNRG::startGeneralDiscovery(uint16_t intervalUnits,
        uint16_t windowUnits, bool filterDuplicates)
{
    mCore.lock();
    const una_ble_status status = una_ble_gap_start_general_discovery_proc(
            intervalUnits, windowUnits, kOwnAddrType,
            filterDuplicates ? 0x01 : 0x00);
    mCore.release();

    if (status != UNA_BLE_STATUS_SUCCESS) {
        // 0xFF blocks for the whole HCI timeout while holding the core mutex,
        // starving the event pump -- the caller's back-off exists for exactly
        // this, so surface the code and let it decide.
        LOG_ERROR("scan-start failed [0x%02X]\n", status);
        return false;
    }
    return true;
}

bool GapScanOpsBlueNRG::terminateGeneralDiscovery()
{
    mCore.lock();
    const una_ble_status status =
            una_ble_gap_terminate_gap_proc(UNA_BLE_GAP_GENERAL_DISCOVERY_PROC);
    mCore.release();

    if (status != UNA_BLE_STATUS_SUCCESS) {
        LOG_WARNING("scan-terminate refused [0x%02X]\n", status);
        return false;
    }
    return true;
}

#if BLE_OBSERVATION_PROBE
bool GapScanOpsBlueNRG::startObservation(uint16_t intervalUnits,
        uint16_t windowUnits)
{
    // Same own-address rule as general discovery (controller privacy: only a
    // resolvable private address is accepted; public/random are rejected 0x42).
    // Filter duplicates ON for the same reason as general discovery: repeat
    // reports otherwise back the controller event queue up into
    // aci_blue_events_lost. Filtering policy ACCEPT_ALL is the whole point.
    mCore.lock();
    const uint8_t status = aci_gap_start_observation_proc(intervalUnits,
            windowUnits, BLE_OBS_SCAN_TYPE_PASSIVE, kOwnAddrType,
            0x01 /* filter duplicates */, BLE_OBS_FILTER_POLICY_ACCEPT_ALL);
    mCore.release();

    // Log whatever the controller said. This one line is the probe's primary
    // result: 0x00 = the coprocessor accepted 0xFCA2.
    LOG_INFO("observation start status 0x%02X\n", status);
    if (status != UNA_BLE_STATUS_SUCCESS) {
        return false;
    }
    return true;
}

bool GapScanOpsBlueNRG::terminateObservation()
{
    mCore.lock();
    const una_ble_status status =
            una_ble_gap_terminate_gap_proc(UNA_BLE_GAP_OBSERVATION_PROC);
    mCore.release();

    if (status != UNA_BLE_STATUS_SUCCESS) {
        LOG_WARNING("observation-terminate refused [0x%02X]\n", status);
        return false;
    }
    return true;
}
#endif


}  /* namespace Ble */
