// Snake, on the VGA. Steer with the arrow keys or WASD in the PC's terminal. P pauses.
//
// Two interrupts drive it. The UART's saves every key, so none gets lost while the game draws.
// The timer's counts steps: in every step the snake moves one pixel. The main program waits for
// steps, and only it draws.
//
// Nothing but the two ends of the snake changes in a step, so only they are drawn.
#include <string.h>
#include "uart.h"

#define TIMER   ((volatile unsigned *)0x05800000)       // 0, 1: mtime, 2, 3: mtimecmp
#define SCREEN  ((unsigned char *)0x04800000)           // 320 x 200 pixels, RRRGGGBB

#define SLOWEST 200000              // Clock cycles in a step, at 18 MHz: 90 pixels per second
#define FASTEST 100000              // 180 pixels per second
#define FASTER  4000                // After every apple

#define COLUMNS 20                  // The field, in cells of 16 x 16 pixels
#define ROWS    11
#define CELL    16
#define TOP     24                  // It starts below the bar with the score
#define BODY    12                  // How wide the snake is
#define EDGE    2                   // From the edge of a cell to the snake

#define BAR     0x4C                // Colours
#define GRASS1  0xB9
#define GRASS2  0x99
#define BLUE1   0x4F
#define BLUE2   0x2B
#define WHITE   0xFF
#define DARK    0x01

enum { RIGHT, DOWN, LEFT, UP };     // d ^ 2 is the opposite of d
static const signed char dx[4] = { 1, 0, -1, 0 }, dy[4] = { 0, 1, 0, -1 };

// ---------------------------------------------------------------- Interrupts

static volatile unsigned steps;                 // Counted by the timer
static volatile unsigned step_time = SLOWEST;
static unsigned long long alarm;
static volatile char keys[16];                  // Typed, but not read yet
static volatile unsigned keys_in, keys_out;

static void set_alarm(unsigned long long time) {
    TIMER[2] = 0xFFFFFFFF;                      // No alarm while only one half is new
    TIMER[3] = time >> 32;
    TIMER[2] = (unsigned)time;
}

// "interrupt" makes GCC save every register it uses, and end with mret
__attribute__((interrupt("machine"), aligned(4))) static void handler(void) {
    unsigned cause, c;
    asm volatile("csrr %0, mcause" : "=r"(cause));
    if (cause == 0x80000007) {                  // The timer
        steps++;
        alarm += step_time;
        set_alarm(alarm);
    } else if (cause == 0x8000000B) {           // The UART
        while (!((c = UART[2]) & 0x100)) keys[keys_in++ % 16] = (char)c;
    }
}

static void interrupts_on(void) {
    alarm = TIMER[0] + step_time;               // Right after a reset, so the upper half is 0
    set_alarm(alarm);
    asm volatile("csrw mtvec, %0" :: "r"(handler));
    asm volatile("csrw mie, %0" :: "r"(1 << 7 | 1 << 11));      // The timer and the UART
    asm volatile("csrsi mstatus, 8");
}

// Until the next interrupt. This CPU doesn't sleep in a wfi: it simply goes on
static void wait(void) { asm volatile("wfi"); }

// ---------------------------------------------------------------- Drawing

static void fill(int x, int y, int width, int height, int color) {
    for (unsigned char *row = SCREEN + y * 320 + x; height--; row += 320) memset(row, color, width);
}

// Letters of 5 x 7 pixels, from '0' to 'Z'. A byte is a column, and its lowest bit is the top
static const unsigned char font[][5] = {
    {0x3E,0x51,0x49,0x45,0x3E}, {0,0x42,0x7F,0x40,0}, {0x42,0x61,0x51,0x49,0x46},                       // 0 1 2
    {0x21,0x41,0x45,0x4B,0x31}, {0x18,0x14,0x12,0x7F,0x10}, {0x27,0x45,0x45,0x45,0x39},                 // 3 4 5
    {0x3C,0x4A,0x49,0x49,0x30}, {1,0x71,9,5,3}, {0x36,0x49,0x49,0x49,0x36}, {6,0x49,0x49,0x29,0x1E},    // 6 7 8 9
    {0}, {0}, {0}, {0}, {0}, {0}, {0},
    {0x7E,0x11,0x11,0x11,0x7E}, {0x7F,0x49,0x49,0x49,0x36}, {0x3E,0x41,0x41,0x41,0x22},                 // A B C
    {0x7F,0x41,0x41,0x22,0x1C}, {0x7F,0x49,0x49,0x49,0x41}, {0x7F,9,9,9,1},                             // D E F
    {0x3E,0x41,0x49,0x49,0x7A}, {0x7F,8,8,8,0x7F}, {0,0x41,0x7F,0x41,0}, {0x20,0x40,0x41,0x3F,1},       // G H I J
    {0x7F,8,0x14,0x22,0x41}, {0x7F,0x40,0x40,0x40,0x40}, {0x7F,2,0x0C,2,0x7F}, {0x7F,4,8,0x10,0x7F},    // K L M N
    {0x3E,0x41,0x41,0x41,0x3E}, {0x7F,9,9,9,6}, {0x3E,0x41,0x51,0x21,0x5E}, {0x7F,9,0x19,0x29,0x46},    // O P Q R
    {0x46,0x49,0x49,0x49,0x31}, {1,1,0x7F,1,1}, {0x3F,0x40,0x40,0x40,0x3F}, {0x1F,0x20,0x40,0x20,0x1F}, // S T U V
    {0x3F,0x40,0x38,0x40,0x3F}, {0x63,0x14,8,0x14,0x63}, {7,8,0x70,8,7}, {0x61,0x51,0x49,0x45,0x43},    // W X Y Z
};

// A letter is 12 x 14 pixels, with the space behind it
static void draw_text(int x, int y, const char *text, int color, int background) {
    for (; *text; text++, x += 12)
        for (int column = 0; column < 6; column++) {
            int bits = column < 5 && *text >= '0' ? font[*text - '0'][column] : 0;
            for (int row = 0; row < 7; row++, bits >>= 1)
                fill(x + 2 * column, y + 2 * row, 2, 2, bits & 1 ? color : background);
        }
}

// Always three places, so a shorter number replaces a longer one
static void draw_number(int x, int y, int number, int color, int background) {
    char text[4] = "   ";
    int place = 2;
    do {
        text[place--] = '0' + number % 10;
        number /= 10;
    } while (number && place >= 0);
    draw_text(x, y, text, color, background);
}

static void draw_apple(int x, int y) {
    static const char picture[BODY][BODY + 1] = {
        "......B.GG..",
        "......BGG...",
        "..RRR.BRRR..",
        ".RRRRRRRRRR.",
        "RRWWRRRRRRRD",
        "RRWRRRRRRRRD",
        "RRRRRRRRRRRD",
        "RRRRRRRRRRDD",
        ".RRRRRRRRRD.",
        ".RRRRRRRRDD.",
        "..RRRRRRDD..",
        "...RR..DD...",
    };
    for (int row = 0; row < BODY; row++)
        for (int column = 0; column < BODY; column++) {
            unsigned char *pixel = SCREEN + (y + row) * 320 + x + column;
            switch (picture[row][column]) {
            case 'R': *pixel = 0xE4; break;
            case 'D': *pixel = 0xA0; break;
            case 'W': *pixel = 0xF6; break;
            case 'G': *pixel = 0x30; break;
            case 'B': *pixel = 0x64; break;
            }
        }
}

// ---------------------------------------------------------------- The snake

// One end of the snake: a square of 12 x 12 pixels. The body is everything between the ends
struct end {
    int x, y;                       // On the screen
    int column, row;                // The cell it is in, or on its way to
    int direction;
};
static struct end head, tail;

static unsigned char taken[ROWS][COLUMNS];      // 1: the snake is in this cell
static unsigned char path[256];                 // The direction out of each cell, for the tail to follow
static unsigned path_in, path_out;
static int length;                              // In cells
static int apple_column, apple_row;
static int score, best;
static int growing;                             // The tail stands still for one cell
static unsigned moved;                          // Steps in this game: 16 are one cell

static int turns[2], turns_waiting;             // Two quick turns are possible, one after the other
static int playing, paused;

static unsigned random_number(void) {           // Xorshift: needs no multiply
    static unsigned x;
    x ^= TIMER[0] | 1;                          // Depends on when keys are pressed, so every game is different
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return x;
}

static int grass(int column, int row) { return (column + row) & 1 ? GRASS2 : GRASS1; }

static void draw_grass(int column, int row) {
    fill(column * CELL, TOP + row * CELL, CELL, CELL, grass(column, row));
}

#define GRASS (-1)                  // For move: the colour depends on the place

// Moves an end by one pixel, and colours the line that it leaves
static void move(struct end *e, int color) {
    int x = e->x + (e->direction == LEFT ? BODY - 1 : 0);
    int y = e->y + (e->direction == UP   ? BODY - 1 : 0);
    if (color == GRASS) color = grass(x / CELL, (y - TOP) / CELL);
    if (dx[e->direction]) fill(x, y, 1, BODY, color);
    else                  fill(x, y, BODY, 1, color);
    e->x += dx[e->direction];
    e->y += dy[e->direction];
}

static void draw_head(void) {
    static const char round[BODY] = { 4, 2, 1, 1 };         // Pixels missing at each side, from the front
    for (int back = 0; back < BODY; back++)
        for (int side = round[back]; side < BODY - round[back]; side++) {
            int color = BLUE1, eye = side < BODY / 2 ? side : BODY - 1 - side;
            if (eye >= 1 && eye <= 3 && back >= 3 && back <= 6)
                color = eye >= 2 && back <= 4 ? DARK : WHITE;
            int x, y;
            switch (head.direction) {
            case RIGHT: x = BODY - 1 - back; y = side; break;
            case LEFT:  x = back;            y = side; break;
            case DOWN:  x = side;            y = BODY - 1 - back; break;
            default:    x = side;            y = back; break;
            }
            SCREEN[(head.y + y) * 320 + head.x + x] = color;
        }
}

// On a free cell. There is always one: the game ends when the snake fills the field
static void new_apple(void) {
    int skip = random_number() % (COLUMNS * ROWS - length);
    for (int row = 0; row < ROWS; row++)
        for (int column = 0; column < COLUMNS; column++)
            if (!taken[row][column] && skip-- == 0) {
                apple_column = column;
                apple_row = row;
                draw_apple(column * CELL + EDGE, TOP + row * CELL + EDGE);
                return;
            }
}

// Both ends are in the middle of a cell. Decides where they go. Returns 0 when the game is over
static int next_cell(void) {
    growing = head.column == apple_column && head.row == apple_row;
    if (growing) {
        score++;
        if (step_time > FASTEST) step_time -= FASTER;
        draw_number(24, 5, score, WHITE, BAR);
        if (length == COLUMNS * ROWS) return 0;
        new_apple();
    } else {                                    // First, because the head may go where the tail was
        taken[tail.row][tail.column] = 0;
        length--;
        tail.direction = path[path_out++ % 256];
        tail.column += dx[tail.direction];
        tail.row    += dy[tail.direction];
    }

    if (turns_waiting) {
        head.direction = turns[0];
        turns[0] = turns[1];
        turns_waiting--;
    }
    head.column += dx[head.direction];
    head.row    += dy[head.direction];
    if (head.column < 0 || head.column >= COLUMNS || head.row < 0 || head.row >= ROWS) return 0;
    if (taken[head.row][head.column]) return 0;
    taken[head.row][head.column] = 1;
    length++;
    path[path_in++ % 256] = head.direction;
    return 1;
}

// Everything moves by one pixel
static int step(void) {
    if (moved % CELL == 0 && !next_cell()) return 0;
    if (!growing) move(&tail, GRASS);
    move(&head, moved & 8 ? BLUE2 : BLUE1);
    draw_head();
    moved++;
    return 1;
}

// ---------------------------------------------------------------- The game

// Handles all keys that were typed, and returns how many
static int read_keys(void) {
    static int escape;                          // An arrow key sends ESC [ A, or ESC O A
    int count = 0;
    for (; keys_out != keys_in; keys_out++, count++) {
        char key = keys[keys_out % 16];
        int turn = -1;
        if (key == 27) { escape = 1; continue; }
        if (escape == 1 && (key == '[' || key == 'O')) { escape = 2; continue; }
        if (escape == 2) {
            if (key == 'A') turn = UP;
            if (key == 'B') turn = DOWN;
            if (key == 'C') turn = RIGHT;
            if (key == 'D') turn = LEFT;
        } else switch (key | 0x20) {            // Upper case too
            case 'w': turn = UP; break;
            case 's': turn = DOWN; break;
            case 'd': turn = RIGHT; break;
            case 'a': turn = LEFT; break;
            case 'p':
                if (!playing) break;
                paused = !paused;
                draw_text(118, 5, paused ? "PAUSED" : "SNAKE ", WHITE, BAR);
                break;
        }
        escape = 0;
        int last = turns_waiting ? turns[turns_waiting - 1] : head.direction;
        if (turn >= 0 && turn != last && turn != (last ^ 2) && turns_waiting < 2) turns[turns_waiting++] = turn;
    }
    return count;
}

static void new_game(void) {
    fill(0, 0, 320, TOP, BAR);
    draw_apple(8, 6);
    draw_text(118, 5, "SNAKE", WHITE, BAR);
    draw_text(220, 5, "BEST", WHITE, BAR);
    draw_number(272, 5, best, WHITE, BAR);
    for (int row = 0; row < ROWS; row++)
        for (int column = 0; column < COLUMNS; column++)
            draw_grass(column, row);

    memset(taken, 0, sizeof taken);
    score = turns_waiting = paused = growing = 0;
    path_in = path_out = moved = 0;
    step_time = SLOWEST;
    draw_number(24, 5, 0, WHITE, BAR);

    // Four cells long. The head starts where the tail is, and leaves the body behind it
    tail.column = 3;
    tail.row = ROWS / 2;
    tail.x = tail.column * CELL + EDGE;
    tail.y = TOP + tail.row * CELL + EDGE;
    tail.direction = RIGHT;
    head = tail;
    for (length = 1; length < 4; length++) {
        taken[head.row][head.column++] = 1;
        path[path_in++] = RIGHT;
        for (int i = 0; i < CELL; i++, moved++) move(&head, moved & 8 ? BLUE2 : BLUE1);
    }
    taken[head.row][head.column] = 1;
    draw_head();
}

static void wait_for_key(void) {
    while (!read_keys()) wait();
}

// Moves the snake until it hits something, or fills the field
static void play(void) {
    unsigned done = steps;                      // The steps while nobody played don't count
    int alive = 1;
    new_apple();
    playing = 1;
    while (alive) {
        wait();
        read_keys();
        while (alive && done != steps) {
            done++;
            if (!paused) alive = step();
        }
    }
    playing = 0;
}

static void show_result(void) {
    int won = length == COLUMNS * ROWS;
    if (score > best) best = score;
    draw_number(272, 5, best, WHITE, BAR);
    fill(80, 64, 160, 88, BAR);
    fill(82, 66, 156, 84, WHITE);
    draw_text(won ? 118 : 106, 76, won ? "YOU WIN" : "GAME OVER", DARK, WHITE);
    draw_text(100, 100, "SCORE", DARK, WHITE);
    draw_number(172, 100, score, 0xE0, WHITE);
    draw_text(94, 124, "PRESS A KEY", DARK, WHITE);
    print("Score: "); print_number(score); print("\r\n");
}

int main(void) {
    print("\r\nSNAKE: steer with the arrow keys or WASD. P pauses. Any key starts\r\n");
    interrupts_on();

    new_game();
    fill(88, 176, 144, 18, WHITE);
    draw_text(94, 178, "PRESS A KEY", DARK, WHITE);
    wait_for_key();
    for (int column = 5; column < 15; column++)                 // Grass over the text
        for (int row = 9; row < ROWS; row++) draw_grass(column, row);

    while (1) {
        play();
        show_result();
        unsigned end = steps;
        while (steps - end < 90) wait();        // The last keys were still for the game
        read_keys();
        wait_for_key();
        new_game();
    }
}
