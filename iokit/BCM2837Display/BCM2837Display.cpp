#include "BCM2837Display.h"
#include "BCM2837Mailbox.h"

#include <IOKit/IOUserClient.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOMessage.h>
#include <kern/clock.h>
#include <mach/mach_time.h>

extern "C" void vc_panic_console_set(vm_offset_t base, uint32_t width, uint32_t height,
    uint32_t rowbytes, uint32_t depth);
extern "C" boolean_t PE_parse_boot_argn(const char *arg_string, void *arg_ptr, int max_arg);

#define super IOGOPFramebuffer
OSDefineMetaClassAndStructors(BCM2837Framebuffer, IOGOPFramebuffer);

enum {
	// Linux include/soc/bcm2835/raspberrypi-firmware.h
	kTagFirmwareRevision  = 0x00000001,
	kTagGetVirtualSize    = 0x00040004,
	kTagGetOverscan       = 0x0004000a,
	kTagGetDisplayTiming  = 0x00040017,
	kTagSetVirtualOffset  = 0x00048009,
	kTagSetPlane          = 0x00048015,
	kTagAnswered          = 0x80000000,

	// the scaler (HVS): bcm283x.dtsi hvs@7e400000, registers in Linux vc4_regs.h
	kScalerPhys           = 0x3f400000,
	kScalerLength         = 0x6000,
	kScalerActiveList0    = 0x30 / 4,
	kScalerStatus0        = 0x48 / 4,
	kScalerStatusStride   = 0x10 / 4,
	kScalerListMemory     = 0x2000 / 4,
	kScalerListWords      = 0x4000 / 4,

	// a revision is the build's Unix time; QEMU, which has no scaler to look at, answers a small number
	kOldestRealFirmware   = 0x50000000,

	kCursorMax            = 64,
	kCursorPitch          = kCursorMax * 4,
	kCursorBytes          = kCursorPitch * kCursorMax,
	kCursorSlots          = 2,
	kCursorPlane          = 7,     // Linux gives the last of the eight to the pointer
	kCursorLayer          = 127,
	kMemoryWC             = kIOWriteCombineCache << 28,   // as IOGOPFramebuffer's kIOGOPFBCacheMode
};

static uint32_t
busAddress(uint64_t phys)
{
	return (uint32_t)phys | 0xc0000000u;   // uncached alias, bcm283x.dtsi dma-ranges
}

static uint64_t
microseconds(void)
{
	uint64_t ns;
	absolutetime_to_nanoseconds(mach_absolute_time(), &ns);
	return ns / 1000;
}

// a tag the firmware knows, answered
static bool
tag(uint32_t id, uint32_t *words, unsigned n)
{
	uint32_t response = 0;
	return BCM2837Mailbox::propertyTagWords(id, words, n, &response) && (response & kTagAnswered) != 0;
}

IOService *
BCM2837Framebuffer::probe(IOService *provider, SInt32 *score)
{
	PE_Video video;
	uint32_t size[2] = { 0, 0 };
	int off = 0;

	// bcm2837_display=0 leaves the screen to IOGOPFramebuffer
	if (PE_parse_boot_argn("bcm2837_display", &off, sizeof(off)) && off == 0)
		return NULL;
	if (!super::probe(provider, score))
		return NULL;
	if (getPlatform() == NULL || getPlatform()->getConsoleInfo(&video) != kIOReturnSuccess ||
	    video.v_baseAddr == 0 || video.v_depth != 32)
		return NULL;
	fPhys = video.v_baseAddr & ~3UL;
	fW = (uint32_t)video.v_width;
	fH = (uint32_t)video.v_height;
	fRow = (uint32_t)video.v_rowBytes;
	if (!tag(kTagGetVirtualSize, size, 2)) {
		IOLog("BCM2837Display: the firmware does not answer about its framebuffer, leaving it to IOGOPFramebuffer\n");
		return NULL;
	}
	fBackRow = bcm2837_back_row(fH);
	if (size[0] != fW || size[1] < fBackRow + fH || ((uint64_t)fBackRow * fRow & PAGE_MASK) != 0)
		fBackRow = 0;
	return this;
}

bool
BCM2837Framebuffer::start(IOService *provider)
{
	uint32_t overscan[4] = { 0, 0, 0, 0 };   // top, bottom, left, right
	uint32_t timing[9] = { 0 };              // struct set_timings, vc4_firmware_kms.c

	fLock = IOLockAlloc();
	fCursorCall = thread_call_allocate(cursorCall, this);
	fCheckCall = thread_call_allocate(checkCall, this);
	if (fLock == NULL || fCursorCall == NULL || fCheckCall == NULL)
		return false;

	fDisplayW = fW;
	fDisplayH = fH;
	fFrameUs = 1000000 / 60;
	if (tag(kTagGetDisplayTiming, timing, 9)) {
		uint32_t w = timing[2] & 0xffff, h = timing[4] >> 16, hz = timing[7] & 0xffff;
		if (w >= 320 && h >= 200) {
			fDisplayW = w;
			fDisplayH = h;
		}
		if (hz >= 20 && hz <= 120)
			fFrameUs = 1000000 / hz;
	}
	if (!tag(kTagGetOverscan, overscan, 4) || overscan[2] + overscan[3] >= fDisplayW ||
	    overscan[0] + overscan[1] >= fDisplayH)
		bzero(overscan, sizeof(overscan));
	fScreen.x = (int32_t)overscan[2];
	fScreen.y = (int32_t)overscan[0];
	fScreen.w = fDisplayW - overscan[2] - overscan[3];
	fScreen.h = fDisplayH - overscan[0] - overscan[1];

	mapScaler();
	if (fBackRow != 0 && !setOffset(0))
		fBackRow = 0;

	fCursorMemory = IOBufferMemoryDescriptor::inTaskWithPhysicalMask(kernel_task,
	    kIODirectionInOut | kIOMemoryPhysicallyContiguous | kIOMapWriteCombineCache | kIOMemoryMapperNone,
	    kCursorBytes * kCursorSlots, 0x3ffff000ULL);
	if (fCursorMemory != NULL && fCursorMemory->prepare() == kIOReturnSuccess) {
		IOByteCount length = 0;
		fCursorPhys = fCursorMemory->getPhysicalSegment(0, &length, kIOMemoryMapperNone);
		bzero(fCursorMemory->getBytesNoCopy(), kCursorBytes * kCursorSlots);
	} else {
		fCursorState = kFailed;
		fCursorWhy = "no memory";
		OSSafeReleaseNULL(fCursorMemory);
	}
	if (fScaler == NULL && fCursorState != kFailed) {
		// nothing could tell whether the pointer is on screen
		fCursorState = kFailed;
		fCursorWhy = "no scaler to check it with";
	}

	if (!super::start(provider))
		return false;
	if (fBackRow != 0) {
		// a panic draws into the buffer on screen, whichever it is by then
		IOMemoryDescriptor *all = IOMemoryDescriptor::withAddressRange(fPhys,
		    (mach_vm_size_t)fRow * (fBackRow + fH), kIODirectionInOut | kIOMemoryMapperNone | kMemoryWC, NULL);
		if (all != NULL) {
			fPanicMap = all->map(kIOMapAnywhere | kIOMapWriteCombineCache);
			all->release();
		}
		if (fPanicMap != NULL)
			vc_panic_console_set((vm_offset_t)fPanicMap->getVirtualAddress(), fW, fH, fRow, 32);
		else
			fBackRow = 0;
	}
	IOLog("BCM2837Display: %ux%u on a %ux%u display, %u us a frame, %s, pointer %s\n", fW, fH,
	    fDisplayW, fDisplayH, fFrameUs, fBackRow ? "two buffers" : "one buffer",
	    fCursorState == kFailed ? fCursorWhy : "by the scaler");
	publish();
	return true;
}

void
BCM2837Framebuffer::stop(IOService *provider)
{
	if (fLock != NULL) {
		presenterGone();
		IOLockLock(fLock);
		fClosing = true;
		IOLockUnlock(fLock);
	}
	if (fCursorCall != NULL) {
		thread_call_cancel_wait(fCursorCall);
		thread_call_free(fCursorCall);
		fCursorCall = NULL;
	}
	if (fCheckCall != NULL) {
		thread_call_cancel_wait(fCheckCall);
		thread_call_free(fCheckCall);
		fCheckCall = NULL;
	}
	// the panic console may still find fPanicMap, as IOGOPFramebuffer's own: neither is released
	if (fCursorMemory != NULL) {
		fCursorMemory->complete();
		OSSafeReleaseNULL(fCursorMemory);
	}
	fScaler = NULL;
	OSSafeReleaseNULL(fScalerMap);
	if (fLock != NULL) {
		IOLockFree(fLock);
		fLock = NULL;
	}
	super::stop(provider);
}

// what pi-report writes on the card
void
BCM2837Framebuffer::publish()
{
	static const char *const names[] = { "a confirmar", "sim", "nao" };

	setProperty("PiDisplayBuffers", fBackRow ? "2" : "1");
	setProperty("PiDisplayFlip", fBackRow ? names[fFlipState] : "nao");
	setProperty("PiDisplayCursor", names[fCursorState]);
	setProperty("PiDisplayCursorWhy", fCursorWhy ? fCursorWhy : "");
	setProperty("PiDisplayFlips", fFlips, 64);
	setProperty("PiDisplayCursorMoves", fCursorMoves, 64);
}

bool
BCM2837Framebuffer::mapScaler()
{
	uint32_t revision[1] = { 0 };

	if (!tag(kTagFirmwareRevision, revision, 1) || revision[0] < kOldestRealFirmware)
		return false;
	IODeviceMemory *memory = IODeviceMemory::withRange(kScalerPhys, kScalerLength);
	if (memory == NULL)
		return false;
	fScalerMap = memory->map(kIOMapAnywhere | kIOMapInhibitCache);
	memory->release();
	if (fScalerMap == NULL)
		return false;
	fScaler = (volatile uint32_t *)fScalerMap->getVirtualAddress();
	return true;
}

uint32_t
BCM2837Framebuffer::scanLists()
{
	uint32_t seen = 0, bytes = fRow * fH;

	if (fScaler == NULL)
		return 0;
	for (uint32_t channel = 0; channel < 3; channel++) {
		if (((fScaler[kScalerStatus0 + channel * kScalerStatusStride] >> 30) & 3) < 2)
			continue;       // disabled, or not started
		volatile const uint32_t *lists = fScaler + kScalerListMemory;
		uint32_t start = fScaler[kScalerActiveList0 + channel] & 0xffff;

		seen |= kSeenList;
		if (bcm2837_list_reads(lists, start, kScalerListWords, busAddress(fPhys), bytes))
			seen |= kSeenBuffer0;
		if (fBackRow != 0 && bcm2837_list_reads(lists, start, kScalerListWords,
		    busAddress(fPhys + (uint64_t)fBackRow * fRow), bytes))
			seen |= kSeenBuffer1;
		if (fCursorPhys != 0 && bcm2837_list_reads(lists, start, kScalerListWords,
		    busAddress(fCursorPhys), kCursorBytes * kCursorSlots))
			seen |= kSeenCursor;
	}
	return seen;
}

bool
BCM2837Framebuffer::setOffset(uint32_t index)
{
	uint32_t row = index ? fBackRow : 0, words[2] = { 0, row };

	__asm__ volatile ("dsb sy" ::: "memory");   // the frame, before the firmware shows it
	return tag(kTagSetVirtualOffset, words, 2) && words[1] == row;
}

// ---- the flip pair

void
BCM2837Framebuffer::presenterInfo(uint64_t out[4])
{
	IOLockLock(fLock);
	out[0] = fW;
	out[1] = fH;
	out[2] = fRow;
	out[3] = fBackRow ? 2 : 1;
	IOLockUnlock(fLock);
}

IOMemoryDescriptor *
BCM2837Framebuffer::copyBuffer(uint32_t index)
{
	if (index > 1 || (index == 1 && fBackRow == 0))
		return NULL;
	// the descriptor carries write-combining itself, as IOGOPFramebuffer::getApertureRange
	return IOMemoryDescriptor::withAddressRange(fPhys + (index ? (uint64_t)fBackRow * fRow : 0),
	    (mach_vm_size_t)fRow * fH, kIODirectionInOut | kIOMemoryMapperNone | kMemoryWC, NULL);
}

IOReturn
BCM2837Framebuffer::flip(uint32_t index, uint64_t *sequence)
{
	if (index > 1)
		return kIOReturnBadArgument;
	IOLockLock(fLock);
	if (fClosing || fBackRow == 0) {
		IOLockUnlock(fLock);
		return kIOReturnNotReady;
	}
	if (!setOffset(index)) {
		IOLog("BCM2837Display: the firmware refused a flip, one buffer from now on\n");
		fFlipState = kFailed;
		fBackRow = 0;
		fFront = 0;
		uint32_t zero[2] = { 0, 0 };
		(void)tag(kTagSetVirtualOffset, zero, 2);
		publish();
		IOLockUnlock(fLock);
		return kIOReturnNotReady;
	}
	fFront = index;
	fFlipTime = microseconds();
	*sequence = ++fFlips;
	if (fPanicMap != NULL)
		vc_panic_console_set((vm_offset_t)fPanicMap->getVirtualAddress() +
		    (index ? (vm_offset_t)fBackRow * fRow : 0), fW, fH, fRow, 32);
	if (fFlipState == kUnknown && fScaler != NULL)
		scheduleCheck(100);
	IOLockUnlock(fLock);
	return kIOReturnSuccess;
}

// free once the display left it: seen in the scaler's list, or a frame and a bit after the flip
IOReturn
BCM2837Framebuffer::acquire(uint32_t index)
{
	IOReturn result = kIOReturnBusy;

	if (index > 1)
		return kIOReturnBadArgument;
	IOLockLock(fLock);
	if (fBackRow == 0 || index == fFront) {
		result = fBackRow == 0 ? kIOReturnSuccess : kIOReturnNotPermitted;
	} else if (microseconds() - fFlipTime > fFrameUs + fFrameUs / 8) {
		result = kIOReturnSuccess;
	} else if (fFlipState == kWorks) {
		uint32_t seen = scanLists(), back = index ? kSeenBuffer1 : kSeenBuffer0;
		uint32_t front = index ? kSeenBuffer0 : kSeenBuffer1;
		if ((seen & front) != 0 && (seen & back) == 0)
			result = kIOReturnSuccess;
	}
	IOLockUnlock(fLock);
	return result;
}

// ---- the pointer

// with fLock held
bool
BCM2837Framebuffer::showCursor(bool on)
{
	uint32_t words[kPlaneWords];
	int part = bcm2837_cursor_plane(words, busAddress(fCursorPhys + fCursorSlot * kCursorBytes), kCursorPitch,
	    on ? fCursorW : 0, on ? fCursorH : 0, fCursorX, fCursorY, fW, fH, fScreen, kCursorPlane, kCursorLayer);

	if (part == 0 && !fCursorShown)
		return true;
	if (!tag(kTagSetPlane, words, kPlaneWords))
		return false;
	fCursorShown = part != 0;
	fCursorWhole = part == 2;
	return true;
}

// with fLock held
void
BCM2837Framebuffer::giveUpCursor(const char *why)
{
	if (fCursorState == kFailed)
		return;
	IOLog("BCM2837Display: the compositor draws the pointer: %s\n", why);
	fCursorOn = false;
	(void)showCursor(false);
	fCursorState = kFailed;
	fCursorWhy = why;
	publish();
}

IOReturn
BCM2837Framebuffer::cursorImage(uint32_t w, uint32_t h, IOExternalMethodArguments *args)
{
	uint8_t row[kCursorPitch];
	IOReturn result = kIOReturnSuccess;

	if (w > kCursorMax || h > kCursorMax)
		return kIOReturnBadArgument;
	const uint32_t bytes = w * h * 4;
	IOLockLock(fLock);
	if (fCursorState == kFailed || fClosing) {
		IOLockUnlock(fLock);
		return kIOReturnUnsupported;
	}
	if (bytes == 0) {
		fCursorOn = false;
		(void)showCursor(false);
		IOLockUnlock(fLock);
		return kIOReturnSuccess;
	}
	// the image that is on screen stays whole while the next one is written
	uint32_t slot = (fCursorSlot + 1) % kCursorSlots;
	uint8_t *to = (uint8_t *)fCursorMemory->getBytesNoCopy() + slot * kCursorBytes;
	if (args->structureInputDescriptor != NULL) {
		IOMemoryDescriptor *from = args->structureInputDescriptor;
		if (from->getLength() < bytes || from->prepare() != kIOReturnSuccess) {
			result = kIOReturnBadArgument;
		} else {
			for (uint32_t y = 0; y < h; y++) {
				bzero(row, sizeof(row));
				from->readBytes((IOByteCount)y * w * 4, row, w * 4);
				memcpy(to + y * kCursorPitch, row, kCursorPitch);
			}
			from->complete();
		}
	} else if (args->structureInput == NULL || args->structureInputSize < bytes) {
		result = kIOReturnBadArgument;
	} else {
		for (uint32_t y = 0; y < h; y++) {
			bzero(row, sizeof(row));
			memcpy(row, (const uint8_t *)args->structureInput + y * w * 4, w * 4);
			memcpy(to + y * kCursorPitch, row, kCursorPitch);
		}
	}
	if (result == kIOReturnSuccess) {
		__asm__ volatile ("dsb sy" ::: "memory");
		fCursorSlot = slot;
		fCursorW = w;
		fCursorH = h;
		fCursorOn = true;
		if (!showCursor(true)) {
			giveUpCursor("the firmware has no plane for it");
			result = kIOReturnUnsupported;
		} else if (fCursorState == kUnknown) {
			scheduleCheck(100);
		}
	}
	IOLockUnlock(fLock);
	return result;
}

// the mailbox takes longer than a mouse report: the move is noted here and sent from a thread,
// which sends only the newest place when several came meanwhile
IOReturn
BCM2837Framebuffer::cursorMove(int32_t x, int32_t y)
{
	IOLockLock(fLock);
	if (fCursorState == kFailed || fClosing) {
		IOLockUnlock(fLock);
		return kIOReturnUnsupported;
	}
	fCursorMoves++;
	if (x != fCursorX || y != fCursorY) {
		fCursorX = x;
		fCursorY = y;
		if (!fCursorDirty && fCursorOn) {
			fCursorDirty = true;
			thread_call_enter(fCursorCall);
		}
	}
	IOLockUnlock(fLock);
	return kIOReturnSuccess;
}

void
BCM2837Framebuffer::cursorCall(thread_call_param_t param, thread_call_param_t)
{
	BCM2837Framebuffer *self = (BCM2837Framebuffer *)param;

	IOLockLock(self->fLock);
	self->fCursorDirty = false;
	if (self->fCursorOn && !self->fClosing && !self->showCursor(true))
		self->giveUpCursor("the firmware stopped moving it");
	IOLockUnlock(self->fLock);
}

// ---- does it reach the screen

void
BCM2837Framebuffer::scheduleCheck(uint32_t ms)
{
	uint64_t deadline;

	clock_interval_to_deadline(ms, kMillisecondScale, &deadline);
	thread_call_enter_delayed(fCheckCall, deadline);
}

void
BCM2837Framebuffer::checkCall(thread_call_param_t param, thread_call_param_t)
{
	((BCM2837Framebuffer *)param)->check();
}

void
BCM2837Framebuffer::check()
{
	IOLockLock(fLock);
	if (fClosing) {
		IOLockUnlock(fLock);
		return;
	}
	const uint32_t seen = scanLists();
	const uint32_t front = fFront ? kSeenBuffer1 : kSeenBuffer0, back = fFront ? kSeenBuffer0 : kSeenBuffer1;
	const bool settled = microseconds() - fFlipTime > 3 * (uint64_t)fFrameUs;
	const bool screen = (seen & (kSeenBuffer0 | kSeenBuffer1)) != 0;
	bool again = false;

	fChecks++;
	if (fBackRow != 0 && fFlipState == kUnknown && fFlips != 0) {
		if (settled && (seen & front) != 0 && (seen & back) == 0) {
			fFlipState = kWorks;
			IOLog("BCM2837Display: flips reach the screen\n");
		} else if (settled && fFront == 1 && (seen & back) != 0 && (seen & front) == 0) {
			IOLog("BCM2837Display: flips do not reach the screen, one buffer from now on\n");
			fFlipState = kFailed;
			(void)setOffset(0);
			fBackRow = 0;
			fFront = 0;
			if (fPanicMap != NULL)
				vc_panic_console_set((vm_offset_t)fPanicMap->getVirtualAddress(), fW, fH, fRow, 32);
		} else {
			again = fChecks < 100;
		}
	}
	if (fCursorState == kUnknown && fCursorOn) {
		if ((seen & kSeenCursor) != 0) {
			fCursorState = kWorks;
			IOLog("BCM2837Display: the scaler draws the pointer\n");
		} else if (fChecks >= 5 && (screen ? fCursorWhole : fChecks >= 50)) {
			giveUpCursor(screen ? "its plane does not reach the screen" : "the screen's list cannot be read");
		} else {
			again = true;
		}
	}
	publish();
	if (again)
		scheduleCheck(100);
	IOLockUnlock(fLock);
}

// the compositor left: whoever draws next knows one buffer only
void
BCM2837Framebuffer::presenterGone()
{
	IOLockLock(fLock);
	fCursorOn = false;
	if (fCursorState != kFailed)
		(void)showCursor(false);
	if (fBackRow != 0 && fFront != 0) {
		(void)setOffset(0);
		fFront = 0;
		fFlipTime = microseconds();
		if (fPanicMap != NULL)
			vc_panic_console_set((vm_offset_t)fPanicMap->getVirtualAddress(), fW, fH, fRow, 32);
	}
	publish();
	IOLockUnlock(fLock);
}

// shutdown and restart: the text console draws into the first buffer
IOReturn
BCM2837Framebuffer::setAttribute(IOSelect attribute, uintptr_t value)
{
	if (attribute == kIOSystemPowerAttribute &&
	    (value == kIOMessageSystemPagingOff || value == kIOMessageSystemWillPowerOff ||
	     value == kIOMessageSystemWillRestart)) {
		presenterGone();
		IOLockLock(fLock);
		fClosing = true;
		IOLockUnlock(fLock);
	}
	return super::setAttribute(attribute, value);
}

// ---- the presenter

#define kPresenterType 'pdpf'

class BCM2837Presenter : public IOUserClient
{
	OSDeclareDefaultStructors(BCM2837Presenter);

	BCM2837Framebuffer *fFramebuffer;

	static IOReturn getInfo(OSObject *target, void *, IOExternalMethodArguments *args);
	static IOReturn flip(OSObject *target, void *, IOExternalMethodArguments *args);
	static IOReturn acquire(OSObject *target, void *, IOExternalMethodArguments *args);
	static IOReturn cursorImage(OSObject *target, void *, IOExternalMethodArguments *args);
	static IOReturn cursorMove(OSObject *target, void *, IOExternalMethodArguments *args);

public:
	bool start(IOService *provider) override;
	IOReturn clientClose(void) override;
	IOReturn clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory) override;
	IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *args,
	    IOExternalMethodDispatch *dispatch, OSObject *target, void *reference) override;
};

OSDefineMetaClassAndStructors(BCM2837Presenter, IOUserClient);

bool
BCM2837Presenter::start(IOService *provider)
{
	fFramebuffer = OSDynamicCast(BCM2837Framebuffer, provider);
	return fFramebuffer != NULL && IOUserClient::start(provider);
}

IOReturn
BCM2837Presenter::clientClose(void)
{
	if (!isInactive())
		fFramebuffer->presenterGone();
	terminate();
	return kIOReturnSuccess;
}

IOReturn
BCM2837Presenter::clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory)
{
	*memory = fFramebuffer->copyBuffer(type);
	*options = kIOMapWriteCombineCache;
	return *memory != NULL ? kIOReturnSuccess : kIOReturnBadArgument;
}

IOReturn
BCM2837Presenter::getInfo(OSObject *target, void *, IOExternalMethodArguments *args)
{
	((BCM2837Presenter *)target)->fFramebuffer->presenterInfo(args->scalarOutput);
	return kIOReturnSuccess;
}

IOReturn
BCM2837Presenter::flip(OSObject *target, void *, IOExternalMethodArguments *args)
{
	uint64_t sequence = 0, ns;
	IOReturn result = ((BCM2837Presenter *)target)->fFramebuffer->flip((uint32_t)args->scalarInput[0], &sequence);

	if (result != kIOReturnSuccess)
		return result;
	absolutetime_to_nanoseconds(mach_absolute_time(), &ns);
	args->scalarOutput[0] = sequence;
	args->scalarOutput[1] = ns;
	return kIOReturnSuccess;
}

IOReturn
BCM2837Presenter::acquire(OSObject *target, void *, IOExternalMethodArguments *args)
{
	return ((BCM2837Presenter *)target)->fFramebuffer->acquire((uint32_t)args->scalarInput[0]);
}

IOReturn
BCM2837Presenter::cursorImage(OSObject *target, void *, IOExternalMethodArguments *args)
{
	if (args->scalarInput[0] > UINT32_MAX || args->scalarInput[1] > UINT32_MAX)
		return kIOReturnBadArgument;
	return ((BCM2837Presenter *)target)->fFramebuffer->cursorImage((uint32_t)args->scalarInput[0],
	    (uint32_t)args->scalarInput[1], args);
}

IOReturn
BCM2837Presenter::cursorMove(OSObject *target, void *, IOExternalMethodArguments *args)
{
	return ((BCM2837Presenter *)target)->fFramebuffer->cursorMove((int32_t)args->scalarInput[0],
	    (int32_t)args->scalarInput[1]);
}

IOReturn
BCM2837Presenter::externalMethod(uint32_t selector, IOExternalMethodArguments *args,
    IOExternalMethodDispatch *, OSObject *, void *reference)
{
	// the numbers are PDDRMFramebuffer's; 2, 3 and 5 export the buffers to a GPU driver, which this is not
	static const IOExternalMethodDispatch methods[] = {
		{ &BCM2837Presenter::getInfo, 0, 0, 4, 0 },
		{ &BCM2837Presenter::flip, 1, 0, 2, 0 },
		{ NULL, 0, 0, 0, 0 },
		{ NULL, 0, 0, 0, 0 },
		{ &BCM2837Presenter::acquire, 1, 0, 0, 0 },
		{ NULL, 0, 0, 0, 0 },
		{ &BCM2837Presenter::cursorImage, 2, kIOUCVariableStructureSize, 0, 0 },
		{ &BCM2837Presenter::cursorMove, 2, 0, 0, 0 },
	};

	if (selector >= sizeof(methods) / sizeof(methods[0]) || methods[selector].function == NULL)
		return kIOReturnUnsupported;
	return IOUserClient::externalMethod(selector, args,
	    (IOExternalMethodDispatch *)&methods[selector], this, reference);
}

IOReturn
BCM2837Framebuffer::newUserClient(task_t owningTask, void *security_id, UInt32 type, IOUserClient **clientH)
{
	// above 2560 pixels IOGOPFramebuffer's half-size mode has its own presenter
	if (type != kPresenterType || scaledActive())
		return super::newUserClient(owningTask, security_id, type, clientH);

	BCM2837Presenter *client = OSTypeAlloc(BCM2837Presenter);
	if (client == NULL)
		return kIOReturnNoMemory;
	if (!client->initWithTask(owningTask, security_id, type)) {
		client->release();
		return kIOReturnError;
	}
	if (!client->attach(this)) {
		client->release();
		return kIOReturnError;
	}
	if (!client->start(this)) {
		client->detach(this);
		client->release();
		return kIOReturnError;
	}
	*clientH = client;
	return kIOReturnSuccess;
}
