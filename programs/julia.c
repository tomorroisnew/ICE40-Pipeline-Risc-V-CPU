// A moving Julia fractal, and how fast the CPU calculates it.
//
// Every point z = (x, y) of the picture repeats one step, z = z * z + c, until it flies away.
// The number of steps is its colour. Moving c a little for each picture changes the shape.
//
// The CPU can't multiply, so it looks squares up in a table. That is enough for a step:
//     x * x - y * y    and    2 * x * y = (x + y) * (x + y) - x * x - y * y
//
// The CPU has no clock to look at either, but the UART is one: it sends 100000 letters per second.
// While the next picture is calculated, the UART always gets something to send, so the number of
// letters is the time.
#include "uart.h"

#define WIDTH   78
#define HEIGHT  22
#define STEPS   32                      // A point that is still here after 32 steps never leaves
#define ONE     (1 << 11)               // Numbers have 11 bits behind the point: this is 1.0
#define LETTERS_PER_SECOND 100000       // 1 Mbit per second, 10 bits per letter

// For each number of steps: the letter, and its colour (4 blue, 6 cyan, 2 green, 3 yellow, 1 red,
// 5 pink, 7 white). The points that never leave stay black
#define LETTERS "  ..::--==++**xxoo##%%&&$$@@@@@@ "
#define COLORS  "444444466666222223333311111555557"

static unsigned short square[4 * ONE + 1];          // The squares of 0.0 to 4.0
static char text[2][WIDTH * HEIGHT * 6 + 200];      // One picture is sent, one is made

static const char *next, *end;          // What the UART still has to send
static unsigned letters;                // How many it got: the stopwatch

// Fill the UART's buffer. Without a picture to send it gets \r: that does nothing on the screen
static inline void feed_uart(void) {
    while (UART[1] & 0x10000) {
        UART[3] = next < end ? *next++ : '\r';
        letters++;
    }
}

static inline int square_of(int a) {
    return square[a < 0 ? -a : a];
}

static inline int steps_of(int x, int y, int cx, int cy) {
    int n = 0;
    while (1) {
        // Outside of -2.0 to 2.0? Then it flies away
        if ((unsigned)(x + 2 * ONE) > 4 * ONE || (unsigned)(y + 2 * ONE) > 4 * ONE) break;
        int xx = square_of(x), yy = square_of(y);
        if (xx + yy > 4 * ONE) break;
        y = square_of(x + y) - xx - yy + cy;
        x = xx - yy + cx;
        if (++n % 4 == 0) {             // The UART only has room for 4 letters, so feed it often
            if (n == STEPS) break;
            feed_uart();
        }
    }
    return n;
}

static char *add(char *to, const char *s) {
    while (*s) *to++ = *s++;
    return to;
}

static char *add_number(char *to, unsigned n) {
    char digits[10];                    // The lowest digit first
    int count = 0;
    do {
        digits[count++] = '0' + n % 10;
        n /= 10;
    } while (n);
    while (count) *to++ = digits[--count];
    return to;
}

int main(void) {
    // The next square is 2 * i + 1 bigger
    unsigned sum = 0;
    for (int i = 0; i <= 4 * ONE; i++) {
        square[i] = sum >> 11;
        sum += 2 * i + 1;
    }

    // c goes around a circle of 0.79, turned like the donut. It has 10 more bits, so that it
    // stays on the circle. It starts at (-0.24, -0.75), where the picture gets interesting
    int cx = -484 * 1024, cy = -1541 * 1024;
    unsigned per_second = 0, pictures = 0;      // pictures: in 10 seconds

    print("\x1b[2J\x1b[?25l");          // Clear the screen, hide the cursor

    for (int picture = 0; ; picture ^= 1) {
        char *to = add(text[picture], "\x1b[H");        // Back to the top left corner
        unsigned steps = 0;
        int color = -1;
        letters = 0;

        int y = -HEIGHT * 96;           // A letter is twice as high as wide: 192 and 96
        for (int row = 0; row < HEIGHT; row++, y += 192) {
            int x = -WIDTH / 2 * 96;
            for (int column = 0; column < WIDTH; column++, x += 96) {
                int n = 0;                      // Four points per letter
                for (int i = 0; i < 4; i++) {
                    n += steps_of(x + (i & 1 ? 48 : 0), y + (i & 2 ? 96 : 0), cx >> 10, cy >> 10);
                    feed_uart();
                }
                steps += n;

                char letter = LETTERS[n / 4];
                char new_color = COLORS[n / 4];
                if (letter != ' ' && new_color != color) {
                    color = new_color;
                    to = add(to, "\x1b[9");
                    *to++ = color;
                    *to++ = 'm';
                }
                *to++ = letter;
            }
            *to++ = '\r';
            *to++ = '\n';
        }

        to = add(to, "\x1b[97mz*z + c: ");
        to = add_number(to, per_second);
        to = add(to, " per second   Pictures: ");
        to = add_number(to, pictures / 10);
        *to++ = '.';
        to = add_number(to, pictures % 10);
        to = add(to, " per second   My own CPU, 18 MHz\x1b[K");

        per_second = steps * (LETTERS_PER_SECOND / 10) / letters * 10;
        while (next < end) feed_uart();         // The rest of the last picture
        pictures = 10 * LETTERS_PER_SECOND / letters;
        next = text[picture];
        end = to;

        cx += cy >> 5;                  // Turn c a little
        cy -= cx >> 5;
    }
}
