package org.amalitech.hub.exception;

/** An update or delete targeted a row that does not exist. */
public class RecordNotFoundException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public RecordNotFoundException(String entity, Object id) {
        super(entity + " " + id + " does not exist", null, null, null);
    }
}
