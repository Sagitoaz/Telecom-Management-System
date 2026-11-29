package com.telecom.credit.it;

import com.telecom.account.queue.MoneyQueue;
import com.telecom.operations.service.ClaimAdmissionControl;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;

import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Kiểm chứng MoneyQueue (BlockingQueue giới hạn + chống enqueue trùng) và ClaimAdmissionControl (Semaphore). Không cần DB. */
@TestMethodOrder(MethodOrderer.MethodName.class)
class MoneyQueueIT {

    @Test
    void AD06_queueIsBoundedAt500AndRejectsWhenFull() {
        MoneyQueue q = new MoneyQueue();
        int accepted = 0;
        for (int i = 0; i < 500; i++) if (q.offer(UUID.randomUUID())) accepted++;
        ItDb.evidence("AD06 accepted=" + accepted + " size=" + q.size() + " remaining=" + q.remainingCapacity());
        assertEquals(500, accepted);
        assertEquals(0, q.remainingCapacity());
        assertFalse(q.offer(UUID.randomUUID()), "Phần tử thứ 501 phải bị từ chối (queue đầy)");
        assertEquals(500, q.size(), "Queue không được vượt dung lượng");
        ItDb.evidence("AD06 offer#501 => false, size vẫn " + q.size());
    }

    @Test
    void AD06b_queueFullThenDrainAcceptsAgain() throws Exception {
        MoneyQueue q = new MoneyQueue();
        List<UUID> ids = new ArrayList<>();
        for (int i = 0; i < 500; i++) {
            UUID id = UUID.randomUUID();
            ids.add(id);
            assertTrue(q.offer(id));
        }
        UUID overflow = UUID.randomUUID();
        assertFalse(q.offer(overflow));
        UUID first = q.take();
        assertEquals(ids.get(0), first, "FIFO");
        q.finish(first);
        assertTrue(q.offer(overflow), "Sau khi có chỗ trống phải nhận lại (cùng operation bị từ chối trước đó)");
        ItDb.evidence("AD06b sau khi take 1 phần tử, offer lại operation từng bị từ chối => true");
    }

    @Test
    void AD07_duplicateOfferIsSuppressed() throws Exception {
        MoneyQueue q = new MoneyQueue();
        UUID id = UUID.randomUUID();
        assertTrue(q.offer(id));
        assertTrue(q.offer(id), "offer trùng trả true nhưng không thêm phần tử");
        assertTrue(q.offer(id));
        assertEquals(1, q.size());
        ItDb.evidence("AD07 offer 3 lần cùng id => size=" + q.size());
        // Đang xử lý (đã take nhưng chưa finish) vẫn bị chặn trùng
        UUID taken = q.take();
        assertEquals(id, taken);
        assertTrue(q.offer(id));
        assertEquals(0, q.size(), "Trong lúc đang xử lý (chưa finish) không được enqueue lại");
        ItDb.evidence("AD07 id đang xử lý (chưa finish): offer lại không tăng size => " + q.size());
        // Sau finish mới được enqueue lại
        q.finish(id);
        assertTrue(q.offer(id));
        assertEquals(1, q.size());
        ItDb.evidence("AD07 sau finish(): offer lại => size=" + q.size());
    }

    @Test
    void AD07b_concurrentDuplicateOffersEnqueueOnce() throws Exception {
        MoneyQueue q = new MoneyQueue();
        UUID id = UUID.randomUUID();
        int threads = 64;
        ExecutorService pool = Executors.newFixedThreadPool(threads);
        CyclicBarrier barrier = new CyclicBarrier(threads);
        List<Future<Boolean>> fs = new ArrayList<>();
        for (int i = 0; i < threads; i++) {
            fs.add(pool.submit(() -> {
                barrier.await();
                return q.offer(id);
            }));
        }
        for (Future<Boolean> f : fs) assertTrue(f.get(20, TimeUnit.SECONDS));
        pool.shutdownNow();
        ItDb.evidence("AD07b 64 thread cùng offer 1 id => size=" + q.size());
        assertEquals(1, q.size());
    }

    @Test
    void AD09_semaphoreAllowsExactly4Permits() {
        ClaimAdmissionControl a = new ClaimAdmissionControl();
        for (int i = 0; i < 4; i++) assertTrue(a.tryAcquire(), "permit #" + (i + 1));
        assertFalse(a.tryAcquire(), "permit #5 phải bị từ chối (không chờ)");
        a.release();
        assertTrue(a.tryAcquire(), "Sau release phải cấp lại được");
        ItDb.evidence("AD09 4 permit đầu true, permit thứ 5 false, sau release() lại true");
    }

    @Test
    void AD09b_semaphoreNeverExceeds4ConcurrentHolders() throws Exception {
        ClaimAdmissionControl a = new ClaimAdmissionControl();
        int threads = 64;
        AtomicInteger inside = new AtomicInteger();
        AtomicInteger max = new AtomicInteger();
        AtomicInteger granted = new AtomicInteger();
        AtomicInteger denied = new AtomicInteger();
        ExecutorService pool = Executors.newFixedThreadPool(threads);
        CyclicBarrier barrier = new CyclicBarrier(threads);
        List<Future<Object>> fs = new ArrayList<>();
        for (int i = 0; i < threads; i++) {
            fs.add(pool.submit(() -> {
                barrier.await();
                for (int k = 0; k < 200; k++) {
                    if (a.tryAcquire()) {
                        granted.incrementAndGet();
                        int now = inside.incrementAndGet();
                        max.accumulateAndGet(now, Math::max);
                        Thread.onSpinWait();
                        inside.decrementAndGet();
                        a.release();
                    } else {
                        denied.incrementAndGet();
                    }
                }
                return null;
            }));
        }
        for (Future<Object> f : fs) f.get(60, TimeUnit.SECONDS);
        pool.shutdownNow();
        ItDb.evidence("AD09b maxConcurrent=" + max.get() + " granted=" + granted.get() + " denied=" + denied.get());
        assertTrue(max.get() <= 4, "Số holder đồng thời không được vượt 4, thực tế " + max.get());
        assertEquals(0, inside.get());
        // Sau cùng vẫn đủ 4 permit (không rò permit)
        for (int i = 0; i < 4; i++) assertTrue(a.tryAcquire());
        assertFalse(a.tryAcquire());
    }
}
