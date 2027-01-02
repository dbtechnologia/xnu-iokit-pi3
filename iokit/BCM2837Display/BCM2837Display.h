/*
 * BCM2837Display - the VideoCore's display for the Raspberry Pi 2B v1.2, 3B
 * and 3B+, on top of upstream's IOGOPFramebuffer.
 *
 * The firmware keeps the HDMI mode, the audio and the framebuffer U-Boot asked
 * for. This class adds what the CPU did by hand until now, through the
 * presenter neuswc already speaks ('pdpf', see PDDRMFramebuffer and
 * IOGOPFramebuffer):
 *
 *   - two scanout buffers, flipped by moving the framebuffer's virtual offset
 *     (property tag 0x00048009). Linux's bcm2708_fb pans the same way. U-Boot
 *     asks for the room (patches/u-boot-video.patch); without it there is one
 *     buffer and the compositor copies into it as before;
 *   - the pointer as a plane of its own, composed by the Hardware Video Scaler
 *     (property tag 0x00048015, SET_PLANE, the call Linux's vc4 driver uses in
 *     its firmware mode), so that moving it repaints nothing.
 *
 * Neither is taken on trust: the driver looks its own buffers up in the
 * scaler's active display list, and turns off whatever is not there. The
 * compositor then draws the pointer, or copies the frame, by itself.
 */
#ifndef _BCM2837DISPLAY_H
#define _BCM2837DISPLAY_H

#include "IOGOPFramebuffer.h"
#include "BCM2837DisplayMath.h"
#include <kern/thread_call.h>
#include <IOKit/IOUserClient.h>

class BCM2837Framebuffer : public IOGOPFramebuffer
{
	OSDeclareDefaultStructors(BCM2837Framebuffer);

public:
	IOService *probe(IOService *provider, SInt32 *score) override;
	bool start(IOService *provider) override;
	void stop(IOService *provider) override;
	IOReturn setAttribute(IOSelect attribute, uintptr_t value) override;
	IOReturn newUserClient(task_t owningTask, void *security_id, UInt32 type,
	    IOUserClient **clientH) override;

	// the presenter's side
	void presenterInfo(uint64_t out[4]);
	IOMemoryDescriptor *copyBuffer(uint32_t index);
	IOReturn flip(uint32_t index, uint64_t *sequence);
	IOReturn acquire(uint32_t index);
	IOReturn cursorImage(uint32_t w, uint32_t h, IOExternalMethodArguments *args);
	IOReturn cursorMove(int32_t x, int32_t y);
	void presenterGone();

private:
	enum State { kUnknown, kWorks, kFailed };

	bool mapScaler();
	// where the display's active lists point: a bit for each buffer found
	enum { kSeenBuffer0 = 1, kSeenBuffer1 = 2, kSeenCursor = 4, kSeenList = 8 };
	uint32_t scanLists();
	bool setOffset(uint32_t index);
	bool showCursor(bool on);
	void giveUpCursor(const char *why);
	void check();
	void scheduleCheck(uint32_t ms);
	void publish();
	static void cursorCall(thread_call_param_t self, thread_call_param_t);
	static void checkCall(thread_call_param_t self, thread_call_param_t);

	IOLock *fLock;
	uint32_t fW, fH, fRow;
	uint64_t fPhys;
	uint32_t fBackRow;            // the row where the second buffer starts, 0 with only one
	bool fClosing;

	uint32_t fFront;
	uint64_t fFlips;
	uint64_t fFlipTime;
	uint32_t fFrameUs;
	State fFlipState;

	IOMemoryMap *fScalerMap;
	volatile uint32_t *fScaler;
	IOMemoryMap *fPanicMap;

	IOBufferMemoryDescriptor *fCursorMemory;
	uint64_t fCursorPhys;
	BCM2837Rect fScreen;          // the framebuffer's place on the display
	uint32_t fDisplayW, fDisplayH;
	uint32_t fCursorW, fCursorH, fCursorSlot;
	int32_t fCursorX, fCursorY;
	bool fCursorOn, fCursorShown, fCursorDirty, fCursorWhole;
	State fCursorState;
	const char *fCursorWhy;
	uint32_t fChecks;
	uint64_t fCursorMoves;
	thread_call_t fCursorCall;
	thread_call_t fCheckCall;
};

#endif
