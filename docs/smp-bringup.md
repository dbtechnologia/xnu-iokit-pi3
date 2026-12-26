# SMP — Raspberry Pi BCM2837

## Hardware contract

Pi 2 Model B v1.2, Pi 3 Model B and Pi 3 Model B+ expose four Cortex-A53 cores. The logical CPU mapping must be reconciled with MPIDR Aff0 (0–3) and the firmware FDT; never infer CPU identity solely from enumeration order.

## Required startup path

1. Read each CPU node and its `enable-method` / release address from the firmware FDT.
2. The firmware FDT reserves physical page 0 (0x0–0x1000) for secondary-CPU startup stubs. U-Boot must set `RPI_EFI_NR_SPIN_PAGES=1` and mark that page `EFI_RESERVED_MEMORY_TYPE`. The EFI loader's `FindXnuWindow/is_window_memory` logic must exclude that descriptor and bound XNU's `physBase/memSize` to the remaining contiguous RAM.
3. Validate alignment, width and physical address of every spin-table slot.
4. Publish the secondary trampoline with the required cache clean and memory barriers before releasing the core from WFE.
5. Confirm secondary entry reaches the XNU CPU-start path with the expected MPIDR and per-CPU data.
6. Keep the primary and secondary CPU timer setup consistent.

## Interrupt topology

- BCM2837 local interrupts use the QA7 local interrupt block and per-core mailboxes.
- Peripheral interrupts use the BCM2835/2836 ARMCTRL block and its documented cascade.
- CPU IPIs, local timer/FIQ and shared peripheral IRQs are separate paths; do not conflate their source numbers or trigger modes.
- CPUIC registration must not wait for every CPU to enable itself during early SMP startup.
- Registration, dispatch, synchronization, unregister and rollback must use one consistent vector lifecycle. A stopped local controller must not leave a vector pointing at a destroyed target.

## Board differences

The CPU/SMP topology is shared across the three supported BCM2837 boards. FDT memory size, firmware release slots, clocks and board revision still need to be read from the actual board. Do not use QEMU memory assumptions or an old hand-maintained DTB as the physical-board source of truth.

## Acceptance

For each of Pi 2 v1.2, Pi 3B and Pi 3B+:
- all four CPUs start exactly once;
- MPIDR-to-logical-CPU mapping is stable;
- IPIs reach the intended CPU;
- timer interrupts advance time on every CPU;
- no vector remains registered after controller stop or failed start;
- cache coherency and memory ordering are correct on physical hardware.

A static source check or QEMU run is not a physical SMP validation.
