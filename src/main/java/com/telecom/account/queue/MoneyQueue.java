
package com.telecom.account.queue;

import org.springframework.stereotype.Component;

import java.util.HashSet;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;

@Component
public class MoneyQueue {

    private static final int QUEUE_CAPACITY = 500;

    private final BlockingQueue<UUID> queue = new ArrayBlockingQueue<>(QUEUE_CAPACITY);

    private final Set<UUID> scheduledOperations = new HashSet<>();

    public synchronized boolean offer(UUID operationId) {

        if (scheduledOperations.contains(operationId)) {
            return true;
        }

        if (!queue.offer(operationId)) {
            return false;
        }

        scheduledOperations.add(operationId);
        return true;
    }

    public UUID take() throws InterruptedException {
        return queue.take();
    }

    public synchronized void finish(UUID operationId) {
        scheduledOperations.remove(operationId);
    }

    public int size() {
        return queue.size();
    }

    public int remainingCapacity() {
        return queue.remainingCapacity();
    }
}
