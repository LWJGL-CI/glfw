import java.awt.EventQueue;
import java.awt.Frame;
import java.awt.Toolkit;
import java.nio.file.Path;

public final class CocoaAWT {
    private static native void test();

    public static void main(String[] args) throws Exception {
        Toolkit.getDefaultToolkit();
        Runnable checkAWT = () -> {
            Frame frame = new Frame();
            frame.pack();
            frame.dispose();
        };

        EventQueue.invokeAndWait(checkAWT);
        System.load(Path.of(args[0]).toAbsolutePath().toString());
        test();

        EventQueue.invokeAndWait(checkAWT);
        System.out.println("Cocoa AWT tests passed");
    }
}
