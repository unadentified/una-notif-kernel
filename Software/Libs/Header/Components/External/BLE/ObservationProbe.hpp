/**
 ******************************************************************************
 * @file    ObservationProbe.hpp
 * @brief   Experimental GAP observation procedure (ACI 0xFCA2) probe.
 ******************************************************************************
 *
 * COMPILE FLAG, DEFAULT OFF. BLE_OBSERVATION_PROBE=1 is only ever set by
 * scripts/build-probe-observation.sh, which also links a locally patched copy of
 * libuna_vendor.a (scripts/patch-vendor-observation.sh). With the flag off,
 * every declaration and call site here compiles out and the image is unchanged.
 *
 * WHY: GAP general discovery (0xFC97) reports only advertisers whose Flags AD
 * marks them general/limited discoverable. An AirTag (and many iBeacons) send a
 * single 31-byte 0xFF manufacturer-data structure with no Flags AD at all, so
 * general discovery cannot report them. The observation procedure (0xFCA2) is
 * specified to report every advertiser.
 *
 * WHAT THE VENDOR LIBRARY ACTUALLY CONTAINS (evidence, not a guess):
 *   arm-none-eabi-objdump -d --disassemble=aci_gap_start_observation_proc
 *       st_ble.o     (from Software/ThirdParty/VendorLib/lib/libuna_vendor.a)
 *
 *     0:  push {r4, r5, r6, lr}
 *     2:  sub  sp, #288                ; locals
 *     4:  strb.w r3, [sp, #33]         ; byte param  #4 (r3)
 *     8:  ldrb.w r3, [sp, #304]        ; byte param  #5 (first stack slot)
 *     c:  strb.w r2, [sp, #32]         ; byte param  #3 (r2)
 *    10:  strb.w r3, [sp, #34]
 *    14:  ldrb.w r3, [sp, #308]        ; byte param  #6 (second stack slot)
 *    1a:  strb.w r3, [sp, #35]
 *    24:  movs r3, #15                 ; command descriptor field
 *    34:  strh.w r0, [sp, #28]         ; 16-bit param #1 (r0)
 *    40:  strh.w r6, [sp, #30]         ; 16-bit param #2 (r1, moved to r6)
 *    5c:  .word 0x00a2003f             ; OGF 0x3F | OCF 0x00A2 => opcode 0xFCA2
 *
 *   SP after "push(16) + sub(288)" is entry-SP - 304, so [sp,#304] and [sp,#308]
 *   are the first and second stack arguments. The payload it builds is 8 bytes:
 *   two 16-bit values followed by four bytes. Compare the 4-parameter general
 *   discovery in the same object, whose payload is 6 bytes and whose opcode
 *   word is 0x0097003f (0xFC97) with no stack reads at all.
 *
 *   Six parameters, widths 16/16/8/8/8/8 -- identical to the STM32WB form
 *   (AN5270 ACI_GAP_START_OBSERVATION_PROC input table):
 *       aci_gap_start_observation_proc(uint16_t LE_Scan_Interval,
 *               uint16_t LE_Scan_Window, uint8_t LE_Scan_Type,
 *               uint8_t Own_Address_Type, uint8_t Filter_Duplicates,
 *               uint8_t Scanning_Filter_Policy);
 *
 *   NOTE the disagreement with UM1865 (BlueNRG-MS) Table 115, which lists five
 *   parameters in the order Scan_Type, Scan_Interval, Scan_Window,
 *   Own_Address_Type, filterDuplicates (7-byte payload). The vendor object does
 *   NOT implement that layout: it is the STM32WB-era ACI definition. So the
 *   command this probe sends is byte-for-byte what the ST host library sends,
 *   but whether the watch's BlueNRG-2 firmware accepts that encoding is exactly
 *   the open question the probe exists to answer. A rejection comes back as a
 *   status byte (0x01 unknown command, 0x12 invalid parameter, 0x0C command
 *   disallowed); it is logged, not assumed.
 *
 ******************************************************************************
 */

#ifndef BLE_OBSERVATION_PROBE_HPP
#define BLE_OBSERVATION_PROBE_HPP

#include <cstdint>

/**
 * @brief   Build the observation probe into the image. 0 (default) removes all
 *          of it. scripts/build-probe-observation.sh passes -DBLE_OBSERVATION_PROBE=1.
 */
#ifndef BLE_OBSERVATION_PROBE
#define BLE_OBSERVATION_PROBE 0
#endif

#if BLE_OBSERVATION_PROBE

extern "C" {

/**
 * @brief   GAP observation procedure start, ACI 0xFCA2.
 * @note    Exported LOCAL by the vendor archive; only linkable after
 *          scripts/patch-vendor-observation.sh globalizes it in a local copy.
 * @retval  ACI status; 0x00 on success.
 */
uint8_t aci_gap_start_observation_proc(uint16_t le_scan_interval,
        uint16_t le_scan_window, uint8_t le_scan_type,
        uint8_t own_address_type, uint8_t filter_duplicates,
        uint8_t scanning_filter_policy);

} /* extern "C" */

/**
 * @brief   GAP procedure-complete code for the observation procedure.
 * @note    UM1865 lists 0x80 under the aci_gap_proc_complete_event procedure
 *          codes ("OBSERVATION_PROC"). Some stacks use 0x07; if the controller
 *          answers with an unexpected code the probe logs it verbatim, so the
 *          log is the authority, not this constant.
 */
#define UNA_BLE_GAP_OBSERVATION_PROC 0x80

/// LE_Scan_Type: passive (no SCAN_REQ is transmitted).
#define BLE_OBS_SCAN_TYPE_PASSIVE 0x00

/// Scanning_Filter_Policy: unfiltered -- process every advertising PDU.
#define BLE_OBS_FILTER_POLICY_ACCEPT_ALL 0x00

#endif /* BLE_OBSERVATION_PROBE */

#endif /* BLE_OBSERVATION_PROBE_HPP */
