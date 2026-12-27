// Shows how fast the CPU goes through instructions, on the VGA.
//
// The CPU can't count its own cycles, but the VGA is a clock: a picture takes exactly 320000 cycles.
// So a test runs for one picture and counts its instructions. In the next picture the screen is
// drawn, and then comes the next test.
#include <string.h>

#define SCREEN   ((unsigned char *)0x04800000)                  // 320 x 200 pixels, RRRGGGBB
#define COUNTER  ((volatile unsigned short *)0x04810000)        // Counts the pictures on the monitor

#define WIDTH    320
#define CYCLES   320000             // In one picture. 56.25 pictures are one second
#define TESTS    6

#define TRACK_X  96                 // The moving lights: 160 pixels wide, with one light every 80
#define TRACK_W  160
#define GAP      80
#define TRACK_Y  54                 // The first track, and the distance to the next one
#define TRACK_H  15

#define SLOW_Y   162                // The slow motion strip. A cycle is 8 pixels wide
#define WHITE    0xFF
#define GREY     0x92

static const char *const names[TESTS] = { "SEPARATE ADDS", "CHAINED ADDS", "CHECKSUM", "LOADS", "STORES", "JUMPS" };
static const unsigned char colors[TESTS] = { 0x1D, 0x1F, 0xFC, 0xF0, 0xE6, 0x8F };

static unsigned count[TESTS];       // Instructions in one picture

// ---------------------------------------------------------------- The tests

// Repeats the code until the next picture starts, and returns how many times
#define REPEAT(code) ({                                                     \
    unsigned rounds = 0, now = *COUNTER;                                    \
    asm volatile("1:\n" code                                                \
        "addi %0, %0, 1\n"                                                  \
        "lhu  t1, 0(%1)\n"                                                  \
        "beq  t1, %2, 1b\n"                                                 \
        : "+r"(rounds) : "r"(COUNTER), "r"(now), "r"(data)                  \
        : "t0", "t1", "t2", "t3", "t4", "memory");                          \
    rounds; })

// 64 instructions, 4 times. With the loops around them, that is 268 instructions per round
#define BLOCK(four) "li t0, 4\n 2:\n .rept 16\n" four ".endr\n addi t0, t0, -1\n bnez t0, 2b\n"

static unsigned run_test(int test) {
    static unsigned data[8];
    switch (test) {
    case 0:                         // Nobody waits for another one
        return 268 * REPEAT(BLOCK("add t1, %1, %2\n add t2, %1, %2\n add t3, %1, %2\n add t4, %1, %2\n"));
    case 1:                         // Everyone needs the result of the one before
        return 268 * REPEAT(BLOCK("addi t1, t1, 1\n addi t1, t1, 1\n addi t1, t1, 1\n addi t1, t1, 1\n"));
    case 2:                         // Real code: mixes 32 bytes into one number. 261 instructions
        return 261 * REPEAT("li t0, 32\n mv t1, %3\n"
            "2: lbu t2, 0(t1)\n addi t1, t1, 1\n xor t3, t3, t2\n slli t4, t3, 5\n srli t3, t3, 27\n"
            "or t3, t3, t4\n addi t0, t0, -1\n bnez t0, 2b\n");
    case 3:
        return 268 * REPEAT(BLOCK("lw t1, 0(%3)\n lw t2, 4(%3)\n lw t3, 8(%3)\n lw t4, 12(%3)\n"));
    case 4:
        return 268 * REPEAT(BLOCK("sw t1, 0(%3)\n sw t1, 4(%3)\n sw t1, 8(%3)\n sw t1, 12(%3)\n"));
    default:                        // Each one jumps to the next
        return 268 * REPEAT(BLOCK("j .+4\n j .+4\n j .+4\n j .+4\n"));
    }
}

// ---------------------------------------------------------------- Text

// Letters of 5 x 7 pixels, from ',' to 'Z'. A byte is a column, and its lowest bit is the top
static const unsigned char font[][5] = {
    {0,0x50,0x30,0,0}, {8,8,8,8,8}, {0,0x60,0x60,0,0}, {0x20,0x10,8,4,2},                               // , - . /
    {0x3E,0x51,0x49,0x45,0x3E}, {0,0x42,0x7F,0x40,0}, {0x42,0x61,0x51,0x49,0x46},                       // 0 1 2
    {0x21,0x41,0x45,0x4B,0x31}, {0x18,0x14,0x12,0x7F,0x10}, {0x27,0x45,0x45,0x45,0x39},                 // 3 4 5
    {0x3C,0x4A,0x49,0x49,0x30}, {1,0x71,9,5,3}, {0x36,0x49,0x49,0x49,0x36}, {6,0x49,0x49,0x29,0x1E},    // 6 7 8 9
    {0,0x36,0x36,0,0}, {0}, {0}, {0x14,0x14,0x14,0x14,0x14}, {0}, {0}, {0},                             // : and =
    {0x7E,0x11,0x11,0x11,0x7E}, {0x7F,0x49,0x49,0x49,0x36}, {0x3E,0x41,0x41,0x41,0x22},                 // A B C
    {0x7F,0x41,0x41,0x22,0x1C}, {0x7F,0x49,0x49,0x49,0x41}, {0x7F,9,9,9,1},                             // D E F
    {0x3E,0x41,0x49,0x49,0x7A}, {0x7F,8,8,8,0x7F}, {0,0x41,0x7F,0x41,0}, {0x20,0x40,0x41,0x3F,1},       // G H I J
    {0x7F,8,0x14,0x22,0x41}, {0x7F,0x40,0x40,0x40,0x40}, {0x7F,2,0x0C,2,0x7F}, {0x7F,4,8,0x10,0x7F},    // K L M N
    {0x3E,0x41,0x41,0x41,0x3E}, {0x7F,9,9,9,6}, {0x3E,0x41,0x51,0x21,0x5E}, {0x7F,9,0x19,0x29,0x46},    // O P Q R
    {0x46,0x49,0x49,0x49,0x31}, {1,1,0x7F,1,1}, {0x3F,0x40,0x40,0x40,0x3F}, {0x1F,0x20,0x40,0x20,0x1F}, // S T U V
    {0x3F,0x40,0x38,0x40,0x3F}, {0x63,0x14,8,0x14,0x63}, {7,8,0x70,8,7}, {0x61,0x51,0x49,0x45,0x43},    // W X Y Z
};

static void draw_text(int x, int y, const char *text, int color) {
    for (; *text; text++, x += 6) {
        for (int column = 0; column < 5; column++) {
            int bits = *text >= ',' ? font[*text - ','][column] : 0;
            unsigned char *pixel = SCREEN + y * WIDTH + x + column;
            for (int row = 0; row < 7; row++, bits >>= 1, pixel += WIDTH) *pixel = bits & 1 ? color : 0;
        }
    }
}

// A digit of the big number. Every pixel of the letter becomes 4 x 3 pixels
static void draw_big(int x, int y, char letter) {
    static const unsigned char shades[7] = { 0xFF, 0xFE, 0xFD, 0xF9, 0xF5, 0xF1, 0xED };
    for (int row = 0; row < 7; row++) {
        unsigned char line[24] = {0};
        for (int i = 0; i < 20; i++)
            if (letter >= ',' && font[letter - ','][i >> 2] >> row & 1) line[i] = shades[row];
        for (int i = 0; i < 3; i++) memcpy(SCREEN + (y + 3 * row + i) * WIDTH + x, line, 24);
    }
}

// Writes n at the end of the text, with a comma after every three digits, and spaces in front
static void write_number(char *text, int length, unsigned n) {
    text[length] = 0;
    for (int digits = 0; length > 0; digits++) {
        if (digits > 0 && digits % 3 == 0) text[--length] = n ? ',' : ' ';
        if (length == 0) break;
        text[--length] = n || digits == 0 ? '0' + n % 10 : ' ';
        n /= 10;
    }
}

// Writes n / 10 or n / 100, for example 176 as 17.6
static void write_decimal(char *text, int length, int after_point, unsigned n) {
    text[length] = 0;
    for (int digits = 0; length > 0; digits++) {
        if (digits == after_point) { text[--length] = '.'; if (length == 0) break; }
        text[--length] = n || digits <= after_point ? '0' + n % 10 : ' ';
        n /= 10;
    }
}

// ---------------------------------------------------------------- The moving lights

static unsigned char lights[TESTS][2][TRACK_W + GAP];   // The bright middle, and the darker edge
static unsigned position[TESTS];                        // In 1/256 of a pixel

static int darker(int color, int level) {               // level 8: the colour itself, 0: black
    return ((color >> 5) * level >> 3) << 5 | ((color >> 2 & 7) * level >> 3) << 2 | (color & 3) * level >> 3;
}

static void make_lights(void) {
    for (int test = 0; test < TESTS; test++)
        for (int x = 0; x < TRACK_W + GAP; x++) {
            int behind = GAP - 1 - x % GAP;             // How far behind the front of the light
            int level = behind < 64 ? 8 - (behind >> 3) : 0;
            lights[test][0][x] = behind < 3 ? WHITE : darker(colors[test], level);
            lights[test][1][x] = behind < 3 ? 0 : darker(colors[test], level >> 1);
        }
}

static void move_lights(int test) {
    static unsigned line[2][TRACK_W / 4];               // Words, so that memcpy is fast
    position[test] += count[test] >> 7;                 // One instruction per cycle: 10 pixels
    if (position[test] >= GAP << 8) position[test] -= GAP << 8;

    int start = GAP - (position[test] >> 8);
    unsigned char *out = SCREEN + (TRACK_Y + test * TRACK_H) * WIDTH + TRACK_X;
    memcpy(line[0], lights[test][0] + start, TRACK_W);
    memcpy(line[1], lights[test][1] + start, TRACK_W);
    for (int y = 0; y < 7; y++) memcpy(out + y * WIDTH, line[y == 0 || y == 6], TRACK_W);
}

// ---------------------------------------------------------------- Slow motion

// One cycle takes 1/18 of a second here, a million times longer than it really does. In every
// cycle where an instruction is finished, there is a block. The average is right, but not the
// exact order: that isn't visible for a program.
static unsigned char blocks[WIDTH / 8 + 1];             // The colour of each cycle, the newest first
static unsigned slow_position, unfinished;

static void move_slow_motion(int test) {
    static unsigned line[(WIDTH + 8) / 4], ticks[(WIDTH + 8) / 4];
    slow_position += 1311;                              // 5.12 pixels, in 1/256
    if (slow_position >= 8 << 8) {
        slow_position -= 8 << 8;
        memmove(blocks + 1, blocks, WIDTH / 8);
        unfinished += count[test];
        blocks[0] = unfinished >= CYCLES ? colors[test] : 0x24;
        if (unfinished >= CYCLES) unfinished -= CYCLES;
    }
    int shift = slow_position >> 8;                     // The strip moves right, by 0 to 7 pixels
    unsigned char *out = (unsigned char *)line, *tick = (unsigned char *)ticks;
    for (int x = 0; x < WIDTH; x++) {
        int in_cycle = (x - shift) & 7;
        out[x] = in_cycle < 6 ? blocks[(x - shift + 8) >> 3] : 0;
        tick[x] = in_cycle == 7 ? GREY : 0;
    }
    for (int y = 0; y < 10; y++) memcpy(SCREEN + (SLOW_Y + y) * WIDTH, line, WIDTH);
    for (int y = 11; y < 13; y++) memcpy(SCREEN + (SLOW_Y + y) * WIDTH, ticks, WIDTH);
}

// ---------------------------------------------------------------- The numbers

static void show_speed(int test) {                      // Millions of instructions per second
    char text[5];
    write_decimal(text, 4, 1, (count[test] * 225 / 4 + 50000) / 100000);
    draw_text(264, TRACK_Y + test * TRACK_H, text, WHITE);
}

static void show_all_tests(void) {                      // The big number: the six tests together
    static char old[11];
    char text[11];
    unsigned sum = 0;
    for (int test = 0; test < TESTS; test++) sum += count[test];
    write_number(text, 10, sum * 75 / 8);               // Six pictures are 6 / 56.25 of a second
    for (int i = 0; i < 10; i++)
        if (text[i] != old[i]) draw_big(28 + 24 * i, 14, old[i] = text[i]);
}

static void show_total(unsigned more) {                 // Digit by digit, so it never gets too big
    static char total[] = "              0";
    int i = 14;
    for (int digits = 0; more > 0 && i >= 0; i--, digits++) {
        if (digits > 0 && digits % 3 == 0) total[i--] = ',';
        more += total[i] == ' ' ? 0 : total[i] - '0';
        total[i] = '0' + more % 10;
        more /= 10;
    }
    draw_text(226, 189, total, WHITE);
}

static void show_slow_test(int test) {
    static const char spaces[] = "             ";
    char text[5];
    int length = strlen(names[test]);
    draw_text(148, 150, names[test], colors[test]);
    draw_text(148 + 6 * length, 150, spaces + length, 0);
    write_decimal(text, 4, 2, count[test] / (CYCLES / 100));
    draw_text(234, 150, text, WHITE);
}

static void wait_for_picture(void) {                    // Until the screen has just finished one
    unsigned now = *COUNTER;
    while (*COUNTER == now) {}
}

int main(void) {
    memset(SCREEN, 0, WIDTH * 200);
    make_lights();
    draw_text(4, 3, "MY CPU: OUT OF ORDER, 18 MHZ", GREY);
    draw_text(91, 39, "INSTRUCTIONS PER SECOND", 0xF5);
    for (int test = 0; test < TESTS; test++) {
        draw_text(4, TRACK_Y + test * TRACK_H, names[test], colors[test]);
        draw_text(294, TRACK_Y + test * TRACK_H, "M/S", GREY);
    }
    draw_text(4, 150, "1,000,000 TIMES SLOWER:", GREY);
    draw_text(264, 150, "/ CYCLE", GREY);
    draw_text(4, 178, "BLOCK = INSTRUCTION, LINE = CYCLE", GREY);
    draw_text(4, 189, "INSTRUCTIONS COUNTED SO FAR", GREY);

    wait_for_picture();
    for (int test = 0; test < TESTS; test++) count[test] = run_test(test);  // A first value for all

    int slow_test = 0, rounds = 0;
    while (1) {
        for (int test = 0; test < TESTS; test++) {
            for (int i = 0; i < TESTS; i++) move_lights(i);
            move_slow_motion(slow_test);
            show_speed(test);
            show_total(count[test]);
            if (test == 0) {
                show_all_tests();
                if (rounds == 0) show_slow_test(slow_test);
            }
            wait_for_picture();
            count[test] = run_test(test);
        }
        if (++rounds == 24) {                          // The next test in slow motion, every 5 seconds
            rounds = 0;
            slow_test = slow_test == TESTS - 1 ? 0 : slow_test + 1;
        }
    }
}
