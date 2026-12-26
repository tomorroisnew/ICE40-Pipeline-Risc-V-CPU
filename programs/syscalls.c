// Tests system calls: a tiny OS, and a program that calls it with ecall.
//
//     program: ecall  ->  trap (saves the registers)  ->  handle (does the work)  ->  mret
//
// a7 is the number of the call, a0 and a1 are its arguments, and the answer comes back in a0.
// Compile it with -march=rv32i_zicsr, because it uses CSRs
#include "uart.h"

#define PRINT 1                         // a0: the text
#define ADD   2                         // Answer: a0 + a1
#define COUNT 3                         // Answer: how many calls there were

#define INTERRUPTS_ON 8                 // MIE, a bit of mstatus

#define read_csr(name) ({ unsigned value; asm volatile("csrr %0, " #name : "=r"(value)); value; })

// ---------------- The OS ----------------
static unsigned calls;
static unsigned status_in_os;           // mstatus during the last call

unsigned handle(unsigned a, unsigned b, unsigned number) {
    unsigned cause = read_csr(mcause);
    if (cause != 11) {                  // 11: an ecall. Nothing else can happen yet
        print("FAIL: mcause is ");
        print_number(cause);
        while (1) {}
    }
    calls++;
    status_in_os = read_csr(mstatus);

    switch (number) {
        case PRINT: print((const char *)a); return 0;
        case ADD:   return a + b;
        case COUNT: return calls;
        default:    return -1;
    }
}

// ecall jumps here. The program doesn't expect its registers to change, so save all that
// handle may use. The others handle saves itself, like every C function
void trap(void);
asm(
    ".align 2                \n"        // mtvec needs an address that is a multiple of 4
    "trap:                   \n"
    "    addi sp, sp, -64    \n"
    "    sw   ra,  0(sp)     \n"
    "    sw   t0,  4(sp)     \n"
    "    sw   t1,  8(sp)     \n"
    "    sw   t2, 12(sp)     \n"
    "    sw   t3, 16(sp)     \n"
    "    sw   t4, 20(sp)     \n"
    "    sw   t5, 24(sp)     \n"
    "    sw   t6, 28(sp)     \n"
    "    sw   a1, 32(sp)     \n"
    "    sw   a2, 36(sp)     \n"
    "    sw   a3, 40(sp)     \n"
    "    sw   a4, 44(sp)     \n"
    "    sw   a5, 48(sp)     \n"
    "    sw   a6, 52(sp)     \n"
    "    sw   a7, 56(sp)     \n"
    "    mv   a2, a7         \n"        // The third argument of handle. a0 and a1 are right already
    "    call handle         \n"        // Its answer is in a0, where the program wants it
    "    csrr t0, mepc       \n"        // Go back to the instruction after the ecall
    "    addi t0, t0, 4      \n"
    "    csrw mepc, t0       \n"
    "    lw   ra,  0(sp)     \n"
    "    lw   t0,  4(sp)     \n"
    "    lw   t1,  8(sp)     \n"
    "    lw   t2, 12(sp)     \n"
    "    lw   t3, 16(sp)     \n"
    "    lw   t4, 20(sp)     \n"
    "    lw   t5, 24(sp)     \n"
    "    lw   t6, 28(sp)     \n"
    "    lw   a1, 32(sp)     \n"
    "    lw   a2, 36(sp)     \n"
    "    lw   a3, 40(sp)     \n"
    "    lw   a4, 44(sp)     \n"
    "    lw   a5, 48(sp)     \n"
    "    lw   a6, 52(sp)     \n"
    "    lw   a7, 56(sp)     \n"
    "    addi sp, sp, 64     \n"
    "    mret                \n"
);

// ---------------- The program ----------------
static inline unsigned system_call(unsigned number, unsigned a, unsigned b) {
    register unsigned a0 asm("a0") = a;
    register unsigned a1 asm("a1") = b;
    register unsigned a7 asm("a7") = number;
    asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a7) : "memory");
    return a0;
}

static int errors;

static void check(const char *what, unsigned got, unsigned expected) {
    print(got == expected ? "ok    " : "FAIL  ");
    print(what);
    print(": ");
    print_number(got);
    print("\r\n");
    if (got != expected) errors++;
}

int main(void) {
    print("\r\nSystem call test\r\n");

    asm volatile("csrw mtvec, %0" : : "r"(trap));               // Where ecall jumps to
    asm volatile("csrs mstatus, %0" : : "r"(INTERRUPTS_ON));    // No device can interrupt yet

    system_call(PRINT, (unsigned)"ok    the OS prints this line\r\n", 0);
    check("20 + 22", system_call(ADD, 20, 22), 42);
    check("calls so far", system_call(COUNT, 0, 0), 3);
    check("interrupts in the OS, 0 is off", (status_in_os & INTERRUPTS_ON) != 0, 0);
    check("interrupts after it, 1 is on", (read_csr(mstatus) & INTERRUPTS_ON) != 0, 1);

    unsigned sum = 0;
    for (int i = 0; i < 100; i++) sum = system_call(ADD, sum, i);
    check("0 + 1 + ... + 99, in 100 calls", sum, 4950);
    check("calls in total", system_call(COUNT, 0, 0), 104);

    print(errors ? "FAIL\r\n" : "PASS\r\n");
}
