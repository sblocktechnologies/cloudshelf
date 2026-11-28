package com.sblock.cloudshelf.feature.sync;

import android.database.Cursor;
import android.database.MatrixCursor;
import android.os.CancellationSignal;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract.Document;
import android.provider.DocumentsContract.Root;
import android.provider.DocumentsProvider;
import java.io.File;
import java.io.FileOutputStream;
import java.io.FileNotFoundException;

/** Separate test-APK UID and class loader: uses only Android/JDK classes.
 * Exposes a synthetic ELF header through RetroArch's absolute-path contract. */
public class CoreFixtureProvider extends DocumentsProvider {
    private File root, core;
    @Override public boolean onCreate() {
        root = new File(getContext().getFilesDir().getParentFile(), "cores");
        root.mkdirs();
        core = new File(root, "fixture_libretro_android.so");
        byte[] bytes = new byte[128];
        bytes[0] = 0x7f; bytes[1] = 69; bytes[2] = 76; bytes[3] = 70;
        bytes[4] = 2; bytes[5] = 1; bytes[6] = 1; bytes[16] = 3; bytes[18] = 62;
        try (FileOutputStream output = new FileOutputStream(core)) { output.write(bytes); }
        catch (Exception error) { throw new IllegalStateException(error); }
        return true;
    }
    @Override public Cursor queryRoots(String[] projection) {
        MatrixCursor cursor = new MatrixCursor(projection != null ? projection : new String[]{Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID, Root.COLUMN_TITLE, Root.COLUMN_FLAGS, Root.COLUMN_MIME_TYPES});
        cursor.newRow().add(Root.COLUMN_ROOT_ID, root.getPath()).add(Root.COLUMN_DOCUMENT_ID, root.getPath())
            .add(Root.COLUMN_TITLE, "CloudShelf core test").add(Root.COLUMN_FLAGS, Root.FLAG_SUPPORTS_IS_CHILD | Root.FLAG_SUPPORTS_CREATE).add(Root.COLUMN_MIME_TYPES, "*/*");
        return cursor;
    }
    private Cursor document(String id, String[] projection) {
        if (!id.equals(root.getPath()) && !id.equals(core.getPath())) throw new IllegalArgumentException("Unknown fixture document");
        File file = new File(id);
        MatrixCursor cursor = new MatrixCursor(projection != null ? projection : new String[]{Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS, Document.COLUMN_SIZE});
        cursor.newRow().add(Document.COLUMN_DOCUMENT_ID, id).add(Document.COLUMN_DISPLAY_NAME, file.getName())
            .add(Document.COLUMN_MIME_TYPE, file.equals(root) ? Document.MIME_TYPE_DIR : "application/octet-stream")
            .add(Document.COLUMN_FLAGS, file.equals(root) ? Document.FLAG_DIR_SUPPORTS_CREATE : Document.FLAG_SUPPORTS_WRITE).add(Document.COLUMN_SIZE, file.equals(root) ? 0L : file.length());
        return cursor;
    }
    @Override public Cursor queryDocument(String id, String[] projection) { return document(id, projection); }
    @Override public Cursor queryChildDocuments(String id, String[] projection, String order) {
        if (!id.equals(root.getPath())) throw new IllegalArgumentException("Unknown fixture directory");
        return document(core.getPath(), projection);
    }
    @Override public String getDocumentType(String id) { return id.equals(root.getPath()) ? Document.MIME_TYPE_DIR : "application/octet-stream"; }
    @Override public boolean isChildDocument(String parent, String child) { return parent.equals(root.getPath()) && child.equals(core.getPath()); }
    @Override public ParcelFileDescriptor openDocument(String id, String mode, CancellationSignal signal) throws FileNotFoundException {
        if (!id.equals(core.getPath()) || !mode.equals("r")) throw new FileNotFoundException("Fixture permits only core reads");
        return ParcelFileDescriptor.open(core, ParcelFileDescriptor.MODE_READ_ONLY);
    }
}
