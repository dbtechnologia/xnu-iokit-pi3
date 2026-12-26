/*
 * BCM2836/BCM2837 QA7 local interrupt controller.
 *
 * This controller is the CPU-local end of the Raspberry Pi 3 interrupt
 * hierarchy. It services each core's LOCAL_IRQ_PENDINGN register, routes
 * mailbox 0 as the per-core IPI, and forwards the ARMCTRL/GPU cascade on
 * local vector 8 to BCM2837InterruptController. Per-core exception handlers
 * are installed by IOCPUInterruptController through ml_install_interrupt_handler;
 * this driver registers and tears down one CPUIC vector per logical CPU.
 *
 * The generic ARM timer is routed as FIQ by the BCM2837 early-start path in
 * XNU start.s. Timer FIQ handling is therefore distinct from this driver's
 * IRQ/mailbox/GPU dispatch path. A successful IOKit registration alone does
 * not prove physical IRQ delivery; that still requires a real Pi 3B+ boot.
 */
#ifndef _BCM2837_LOCAL_INTC_H
#define _BCM2837_LOCAL_INTC_H

#include <IOKit/IOInterruptController.h>
#include <IOKit/IOService.h>
#include <IOKit/IOMemoryDescriptor.h>

class BCM2837LocalIntc : public IOInterruptController
{
	OSDeclareDefaultStructors(BCM2837LocalIntc);

private:
	IOMemoryMap *fRegMap;
	volatile uint32_t *fRegBase;

	// Backlog item 2: one-shot latch + last-seen-value for the "pending0
	// had a bit set other than the GPU IRQ" case handleInterrupt() used to
	// silently ignore - see that function's own comment for the full
	// reasoning (this can't self-clear since QA7's per-core IRQ Source
	// register isn't ack'd here the way BCM2837InterruptController's
	// peripheral pending registers are; a source setting one of these bits
	// gets no chance to be serviced/cleared, so a real occurrence spins
	// forever - flagging it once is strictly better than the prior total
	// silence, without needing to implement mailbox/local-timer handling).
	bool fLoggedUnexpectedPending;
	uint32_t fLastUnexpectedPending;

	enum {
		kNumVectors = 32, // one bank, matches LOCAL_IRQ_PENDINGN(0)'s width

		kRegGPURouting     = 0x0C / sizeof(uint32_t),
		// Core0 Timers interrupt control (QA7 rev3.4 REG_TIMERCONTROL) -
		// gates whether each of the 4 ARM generic timer comparator
		// sources (CNTPSIRQ/CNTPNSIRQ/CNTHPIRQ/CNTVIRQ, bits 0-3) is
		// masked, routed as IRQ (bits 0-3 set), or routed as FIQ (bits
		// 4-7 set) - see start()'s own comment for why this is written
		// explicitly (backlog item 3).
		kRegTimerControl0  = 0x40 / sizeof(uint32_t),
		kRegIRQPending0    = 0x60 / sizeof(uint32_t), // core 0 only - see header
		// DAR-375: core 0 mailbox 0, used as its IPI (as Linux's
		// irq-bcm2836.c does). QA7: LOCAL_MAILBOX_INT_CONTROL0 (bit 0 =
		// mailbox 0 IRQ enable), core 0 mailbox 0 write-set and read /
		// write-1-to-clear. Same offsets in QEMU's model
		// (hw/intc/bcm2836_control.c: REG_MBOXCONTROL 0x50, REG_MBOX0_WR
		// 0x80, REG_MBOX0_RDCLR 0xc0).
		kRegMailboxControl0 = 0x50 / sizeof(uint32_t),
		kRegMailbox0Set0    = 0x80 / sizeof(uint32_t),
		kRegMailbox0Clr0    = 0xC0 / sizeof(uint32_t),

		// DAR-455: per-core strides. Core n's timer control, mailbox
		// control and IRQ pending registers are 4 bytes apart; its four
		// mailboxes (write-set at 0x80, read/clear at 0xC0) are 16 bytes
		// apart (QA7; QEMU hw/intc/bcm2836_control.c:22-26, :173-205).
		kCoreStrideCtl   = 0x04 / sizeof(uint32_t),
		kCoreStrideMbox  = 0x10 / sizeof(uint32_t),
		kMaxCores        = 4,

		kVectorMailbox0 = 4, // bit 4 of LOCAL_IRQ_PENDINGN(n) (QEMU: IRQ_MAILBOX0)
		kVectorGPUIRQ = 8, // bit 8 of LOCAL_IRQ_PENDINGN(n) - real HW bit position
	};

	// DAR-375: the one instance, and the CPU's IPI handler
	// (cpu_signal_handler, from ml_processor_register()), so BCM2837CPU
	// can raise and receive a real IPI through core 0's mailbox 0.
	static BCM2837LocalIntc *sInstance;
	static void (*sIPIHandler)(void);

	// DAR-455: how many cores (0..fNumCores-1) this controller serves,
	// i.e. the CPUs the kernel's topology kept (1 unless cpus=N).
	UInt32 fNumCores;

public:
	/*
	 * DAR-375 IPI support. BCM2837CPU hands over its IPI handler at
	 * initCPU() (which runs before this driver starts) and raises IPIs
	 * with sendIPI(). sendIPI() is a no-op until this driver has started.
	 * start() sends one IPI once the mailbox is live, so a signal posted
	 * in the gap is delivered then.
	 */
	static void setIPIHandler(void (*handler)(void));
	static bool sendIPI(UInt32 core);

	virtual IOService *probe(IOService *provider, SInt32 *score) APPLE_KEXT_OVERRIDE;

	virtual bool init(OSDictionary *propTable) APPLE_KEXT_OVERRIDE;
	virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
	virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE;
	virtual void free(void) APPLE_KEXT_OVERRIDE;

	virtual IOInterruptAction getInterruptHandlerAddress(void) APPLE_KEXT_OVERRIDE;
	virtual IOReturn handleInterrupt(void *refCon, IOService *nub, int source) APPLE_KEXT_OVERRIDE;

	virtual bool vectorCanBeShared(IOInterruptVectorNumber vectorNumber, IOInterruptVector *vector) APPLE_KEXT_OVERRIDE;
	virtual void initVector(IOInterruptVectorNumber vectorNumber, IOInterruptVector *vector) APPLE_KEXT_OVERRIDE;
	virtual int  getVectorType(IOInterruptVectorNumber vectorNumber, IOInterruptVector *vector) APPLE_KEXT_OVERRIDE;
	virtual void disableVectorHard(IOInterruptVectorNumber vectorNumber, IOInterruptVector *vector) APPLE_KEXT_OVERRIDE;
	virtual void enableVector(IOInterruptVectorNumber vectorNumber, IOInterruptVector *vector) APPLE_KEXT_OVERRIDE;
};

#endif /* _BCM2837_LOCAL_INTC_H */
